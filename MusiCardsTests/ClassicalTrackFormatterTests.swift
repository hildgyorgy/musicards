import XCTest
@testable import MusiCards

@MainActor
final class ClassicalTrackFormatterTests: XCTestCase {
    func testLiveTitlesAloneDoNotCreateClassicalWorkGroups() {
        let tracks = [
            track(1, "Live: The Opening"),
            track(2, "Live: The Encore"),
            track(3, "LIVE : II. The Return")
        ]

        let rows = ClassicalTrackFormatter.buildRows(from: tracks)

        XCTAssertEqual(rows, [
            row(1, "Live: The Opening", isMovement: false),
            row(2, "Live: The Encore", isMovement: false),
            row(3, "LIVE : II. The Return", isMovement: false)
        ])
    }

    func testSameWorkTitleStartsNewGroupWhenComposerChanges() {
        let tracks = [
            track(1, "Piano Concerto: I. Allegro"),
            track(2, "Piano Concerto: II. Adagio"),
            track(3, "Piano Concerto: I. Allegro")
        ]

        let rows = ClassicalTrackFormatter.buildRows(from: tracks) { track in
            track.position == 3 ? "Robert Schumann" : "Edvard Grieg"
        }

        XCTAssertEqual(rows, [
            .composerHeader("Edvard Grieg"), .workHeader("Piano Concerto"),
            row(1, "I. Allegro"), row(2, "II. Adagio"),
            .composerHeader("Robert Schumann"), .workHeader("Piano Concerto"),
            row(3, "I. Allegro")
        ])
    }

    func testMissingComposerDoesNotInheritPreviousComposer() {
        let tracks = [
            track(1, "Concerto: I. Allegro"),
            track(2, "Suite: Prelude"),
            track(3, "Suite: Gavotte"),
            track(4, "Sonata: I. Andante")
        ]
        let composers = [1: "Edvard Grieg", 3: "  ", 4: "Edvard Grieg"]

        let rows = ClassicalTrackFormatter.buildRows(from: tracks) { track in
            track.position.flatMap { composers[$0] }
        }

        XCTAssertEqual(rows, [
            .composerHeader("Edvard Grieg"), .workHeader("Concerto"),
            row(1, "I. Allegro"),
            .composerHeader(nil), .workHeader("Suite"),
            row(2, "Prelude"), row(3, "Gavotte"),
            .composerHeader("Edvard Grieg"), .workHeader("Sonata"),
            row(4, "I. Andante")
        ])
    }

    func testStandaloneTracksCloseTheGroupAndTheSameWorkCanReopen() {
        let tracks = [
            track(1, "Suite: I. Prelude"),
            track(2, "Prelude in C"),
            track(3, "Encore"),
            track(4, "Suite: II. Gavotte")
        ]

        let rows = ClassicalTrackFormatter.buildRows(from: tracks) { _ in "Edvard Grieg" }

        XCTAssertEqual(rows, [
            .composerHeader("Edvard Grieg"), .workHeader("Suite"),
            row(1, "I. Prelude"),
            .standaloneSeparator,
            row(2, "Prelude in C", isMovement: false), row(3, "Encore", isMovement: false),
            .composerHeader("Edvard Grieg"), .workHeader("Suite"),
            row(4, "II. Gavotte")
        ])
    }

    func testConsecutiveWorksBySameComposerShareComposerHeader() {
        let tracks = [track(1, "Suite: I. Prelude"), track(2, "Sonata: I. Allegro")]

        let rows = ClassicalTrackFormatter.buildRows(from: tracks) { _ in "Edvard Grieg" }

        XCTAssertEqual(rows, [
            .composerHeader("Edvard Grieg"),
            .workHeader("Suite"), row(1, "I. Prelude"),
            .workHeader("Sonata"), row(2, "I. Allegro")
        ])
    }

    private func track(_ number: Int, _ title: String) -> MBTrack {
        MBTrack(
            id: "track-\(number)", position: number, title: title, length: 60_000,
            recording: MBRecording(id: "recording-\(number)")
        )
    }

    private func row(_ number: Int, _ title: String, isMovement: Bool = true) -> TrackDisplayRow {
        .track(
            releaseTrackID: "track-\(number)", position: number, title: title, length: "1:00",
            recordingID: "recording-\(number)", isMovement: isMovement
        )
    }
}
