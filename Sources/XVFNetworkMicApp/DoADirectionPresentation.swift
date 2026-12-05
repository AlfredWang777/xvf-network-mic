import Foundation

/// Converts the official Seeed board-relative DoA coordinate into a familiar
/// clock-face direction. Looking at the microphone side with the USB/3.5 mm
/// connector edge at the bottom, Seeed defines 0° as 6 o'clock, 90° as
/// 9 o'clock, 180° as 12 o'clock, and 270° as 3 o'clock.
struct XVFDoADirectionPresentation: Sendable, Equatable {
    let normalizedDegrees: Double
    let clockHour: Int

    init?(boardDegrees: Double) {
        guard boardDegrees.isFinite else { return nil }

        var normalized = boardDegrees.truncatingRemainder(dividingBy: 360)
        if normalized < 0 {
            normalized += 360
        }
        normalizedDegrees = normalized

        let sector = Int(floor((normalized + 15) / 30)) % 12
        let rawHour = (6 + sector) % 12
        clockHour = rawHour == 0 ? 12 : rawHour
    }

    var approximateClockText: String {
        "约 \(clockHour) 点钟方向"
    }

    var boardAzimuthText: String {
        let roundedDegrees = Int(normalizedDegrees.rounded()) % 360
        return String(format: "阵列方位 %03d°", roundedDegrees)
    }

    var technicalText: String {
        "\(boardAzimuthText.replacingOccurrences(of: "阵列方位 ", with: ""))（板载）"
    }
}
