//===----------------------------------------------------------------------===//
// Copyright © 2026 Apple Inc. and the Containerization project authors.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//   https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//===----------------------------------------------------------------------===//

#if os(Linux)

import Foundation
import Testing

@testable import VminitdCore

@Suite("Time synchronization tests")
struct TimeSyncTests {
    @Test("slewOffsetNs boundary and clamp checks")
    func slewOffsetCalculations() {
        // Exact match
        #expect(Initd.slewOffsetNs(targetSec: 100, targetUsec: 0, nowSec: 100, nowNsec: 0) == 0)

        // 100ms forward
        #expect(Initd.slewOffsetNs(targetSec: 100, targetUsec: 100_000, nowSec: 100, nowNsec: 0) == 100_000_000)

        // 100ms backward
        #expect(Initd.slewOffsetNs(targetSec: 100, targetUsec: 0, nowSec: 100, nowNsec: 100_000_000) == -100_000_000)

        // Exactly at the 500ms clamp boundary
        #expect(Initd.slewOffsetNs(targetSec: 100, targetUsec: 500_000, nowSec: 100, nowNsec: 0) == 500_000_000)
        #expect(Initd.slewOffsetNs(targetSec: 100, targetUsec: 0, nowSec: 100, nowNsec: 500_000_000) == -500_000_000)

        // Across second boundary: target is 101.100s, now is 100.900s -> +200ms
        #expect(Initd.slewOffsetNs(targetSec: 101, targetUsec: 100_000, nowSec: 100, nowNsec: 900_000_000) == 200_000_000)

        // Across second boundary: target is 100.900s, now is 101.100s -> -200ms
        #expect(Initd.slewOffsetNs(targetSec: 100, targetUsec: 900_000, nowSec: 101, nowNsec: 100_000_000) == -200_000_000)

        // Exceeding 500ms clamp returns nil (will step instead of slew)
        #expect(Initd.slewOffsetNs(targetSec: 100, targetUsec: 500_001, nowSec: 100, nowNsec: 0) == nil)
        #expect(Initd.slewOffsetNs(targetSec: 100, targetUsec: 0, nowSec: 100, nowNsec: 500_000_001) == nil)

        // Seconds delta outside -1...1 returns nil
        #expect(Initd.slewOffsetNs(targetSec: 105, targetUsec: 0, nowSec: 100, nowNsec: 0) == nil)
        #expect(Initd.slewOffsetNs(targetSec: 100, targetUsec: 0, nowSec: 105, nowNsec: 0) == nil)

        // Overflow does not trap
        #expect(Initd.slewOffsetNs(targetSec: Int64.min, targetUsec: 0, nowSec: Int64.max, nowNsec: 0) == nil)
    }

    @Test("expectedOffsetNs models PLL exponential decay")
    func expectedOffsetDecay() {
        let initialOffset: Int64 = 200_000_000 // 200ms

        // Zero elapsed time should equal initial offset
        #expect(Initd.expectedOffsetNs(lastOffset: initialOffset, elapsedNs: 0) == initialOffset)

        // After 15 seconds (tau = 16s, decay factor = exp(-15/16) ~ 0.3916385)
        let expected15s = Initd.expectedOffsetNs(lastOffset: initialOffset, elapsedNs: 15_000_000_000)
        let theoretical15s = Int64(Double(initialOffset) * exp(-15.0 / 16.0))
        #expect(abs(expected15s - theoretical15s) <= 1)

        // After long period (> 120s), offset is fully decayed to 0
        #expect(Initd.expectedOffsetNs(lastOffset: initialOffset, elapsedNs: 120_000_000_000) == 0)
        #expect(Initd.expectedOffsetNs(lastOffset: initialOffset, elapsedNs: 300_000_000_000) == 0)
    }

    @Test("checkOutlier rejects transient transit delays and recovers on subsequent samples")
    func outlierRejectionFlow() {
        var state = Initd.OutlierState()

        // 1. First sample establishes initial baseline
        let sample1Offset: Int64 = -1_000_000 // -1ms
        let sample1Mono: UInt64 = 10_000_000_000 // 10s
        let isOutlier1 = Initd.checkOutlier(offset: sample1Offset, monoNs: sample1Mono, state: &state)
        #expect(!isOutlier1)
        #expect(state.lastOffsetNs == sample1Offset)
        #expect(state.lastMonoNs == sample1Mono)
        #expect(!state.skippedOutlier)

        // 2. Normal sample 15s later with slight drift (~ -1.2ms)
        let sample2Offset: Int64 = -1_200_000
        let sample2Mono: UInt64 = 25_000_000_000 // 25s
        let isOutlier2 = Initd.checkOutlier(offset: sample2Offset, monoNs: sample2Mono, state: &state)
        #expect(!isOutlier2)
        #expect(state.lastOffsetNs == sample2Offset)
        #expect(state.lastMonoNs == sample2Mono)
        #expect(!state.skippedOutlier)

        // 3. Transient transit spike: message delayed by 80ms in runqueue/vsock (offset drops to -81.2ms)
        let sample3Offset: Int64 = -81_200_000
        let sample3Mono: UInt64 = 40_000_000_000 // 40s
        let isOutlier3 = Initd.checkOutlier(offset: sample3Offset, monoNs: sample3Mono, state: &state)
        #expect(isOutlier3)
        // Baseline must be preserved from sample 2!
        #expect(state.lastOffsetNs == sample2Offset)
        #expect(state.lastMonoNs == sample2Mono)
        #expect(state.skippedOutlier)

        // 4. Next sample 15s later arrives on-time; should compare against sample 2 and succeed
        let sample4Offset: Int64 = -1_100_000
        let sample4Mono: UInt64 = 55_000_000_000 // 55s
        let isOutlier4 = Initd.checkOutlier(offset: sample4Offset, monoNs: sample4Mono, state: &state)
        #expect(!isOutlier4)
        #expect(state.lastOffsetNs == sample4Offset)
        #expect(state.lastMonoNs == sample4Mono)
        #expect(!state.skippedOutlier)

        // 5. If two consecutive samples are delayed, second one is NOT skipped
        let delayed1: Int64 = -90_000_000
        let delayed1Mono: UInt64 = 70_000_000_000
        let isOutlier5 = Initd.checkOutlier(offset: delayed1, monoNs: delayed1Mono, state: &state)
        #expect(isOutlier5)
        #expect(state.skippedOutlier)

        let delayed2: Int64 = -91_000_000
        let delayed2Mono: UInt64 = 85_000_000_000
        let isOutlier6 = Initd.checkOutlier(offset: delayed2, monoNs: delayed2Mono, state: &state)
        #expect(!isOutlier6) // Second consecutive is accepted
        #expect(!state.skippedOutlier)
        #expect(state.lastOffsetNs == delayed2)
    }
}

#endif

