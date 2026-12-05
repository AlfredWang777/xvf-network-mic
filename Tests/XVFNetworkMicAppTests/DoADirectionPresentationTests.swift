import Testing

@testable import XVFNetworkMicApp

@Suite("XVF DoA clock direction presentation")
struct DoADirectionPresentationTests {
    @Test(
        "official board axes map to the expected clock positions",
        arguments: [
            (0.0, 6),
            (30.0, 7),
            (60.0, 8),
            (90.0, 9),
            (180.0, 12),
            (270.0, 3),
            (330.0, 5),
        ]
    )
    func officialAxes(degrees: Double, expectedHour: Int) {
        let presentation = XVFDoADirectionPresentation(
            boardDegrees: degrees
        )

        #expect(presentation?.clockHour == expectedHour)
    }

    @Test(
        "clock sectors use nearest thirty degree boundaries",
        arguments: [
            (14.99, 6),
            (15.0, 7),
            (44.99, 7),
            (45.0, 8),
            (344.99, 5),
            (345.0, 6),
            (359.99, 6),
        ]
    )
    func sectorBoundaries(degrees: Double, expectedHour: Int) {
        let presentation = XVFDoADirectionPresentation(
            boardDegrees: degrees
        )

        #expect(presentation?.clockHour == expectedHour)
    }

    @Test("azimuth text is normalized, rounded, and zero padded")
    func azimuthText() {
        #expect(
            XVFDoADirectionPresentation(boardDegrees: 0)?
                .boardAzimuthText == "阵列方位 000°"
        )
        #expect(
            XVFDoADirectionPresentation(boardDegrees: 60.2)?
                .boardAzimuthText == "阵列方位 060°"
        )
        #expect(
            XVFDoADirectionPresentation(boardDegrees: 359.99)?
                .boardAzimuthText == "阵列方位 000°"
        )
        #expect(
            XVFDoADirectionPresentation(boardDegrees: 420)?
                .boardAzimuthText == "阵列方位 060°"
        )
    }

    @Test("non-finite values never produce a direction")
    func rejectsNonFiniteValues() {
        #expect(XVFDoADirectionPresentation(boardDegrees: .nan) == nil)
        #expect(XVFDoADirectionPresentation(boardDegrees: .infinity) == nil)
        #expect(
            XVFDoADirectionPresentation(
                boardDegrees: -.infinity
            ) == nil
        )
    }
}
