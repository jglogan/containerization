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

@testable import ContainerizationOS

struct MountErrorTests {
    /// Mount options can carry credentials (for example `password=` for cifs),
    /// so a failed mount must report where it failed but never the options.
    @Test func failedMountErrorOmitsOptions() throws {
        let secret = "hunter2-s3cret"
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("mount-error-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: target) }

        // An unregistered filesystem type fails regardless of privileges.
        let mount = Mount(
            type: "nosuchfs",
            source: "//server/share",
            target: target,
            options: ["username=alice", "password=\(secret)", "ro"]
        )

        do {
            try mount.mount()
            Issue.record("mounting an unregistered filesystem type should fail")
        } catch {
            let text = "\(error)"
            #expect(text.contains("//server/share"))
            #expect(text.contains(target))
            #expect(text.contains("nosuchfs"))
            #expect(!text.contains(secret))
            #expect(!text.contains("password"))
            #expect(!text.contains("username"))
        }
    }
}
#endif
