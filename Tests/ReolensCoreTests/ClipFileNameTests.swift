import Testing
@testable import ReolensCore

@Suite("Clip file names")
struct ClipFileNameTests {
    @Test("names the camera and the clip, and can't leave the folder or hide the file", arguments: [
        ("Porch", "Mp4Record/2026-05-14/RecS04_055900.mp4", "Porch RecS04_055900"),
        ("../../etc", "clip.MP4", "-..-etc clip"),
        (".Porch", "..", "Porch"),
        ("A/B:C\\D\nE", "x", "A-B-C-D-E x"),
        ("", "", "clip"),
    ])
    func names(camera: String, recording: String, expected: String) {
        #expect(clipFileName(cameraName: camera, recording: recording) == expected)
    }

    @Test("stays within the file system's name limit")
    func length() {
        let name = clipFileName(cameraName: String(repeating: "a", count: 500), recording: String(repeating: "b", count: 500))
        #expect(name.utf8.count < 240)
    }
}
