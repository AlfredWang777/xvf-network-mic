import Foundation

public enum XVFHardwareTelemetryCodec {
    public static func parse(_ datagram: Data) throws -> XVFHardwareTelemetryPacket {
        guard datagram.count == XVFHardwareTelemetryV1.recordBytes else {
            throw XVFHardwareTelemetryProtocolError.wrongRecordLength(
                datagram.count
            )
        }
        let bytes = [UInt8](datagram)
        guard Data(bytes[0..<4]) == XVFHardwareTelemetryV1.magic else {
            throw XVFHardwareTelemetryProtocolError.badMagic
        }
        guard bytes[4] == XVFHardwareTelemetryV1.version else {
            throw XVFHardwareTelemetryProtocolError.unsupportedVersion(bytes[4])
        }
        guard bytes[5] == XVFHardwareTelemetryV1.headerBytes else {
            throw XVFHardwareTelemetryProtocolError.unsupportedHeaderLength(
                bytes[5]
            )
        }
        let recordBytes = XVFBigEndian.readUInt16(bytes, at: 6)
        guard recordBytes == UInt16(XVFHardwareTelemetryV1.recordBytes) else {
            throw XVFHardwareTelemetryProtocolError.unsupportedRecordLength(
                recordBytes
            )
        }
        let flagsRaw = XVFBigEndian.readUInt32(bytes, at: 8)
        guard flagsRaw & ~XVFHardwareTelemetryFlags.known.rawValue == 0 else {
            throw XVFHardwareTelemetryProtocolError.unknownFlags(flagsRaw)
        }
        let validityRaw = XVFBigEndian.readUInt32(bytes, at: 56)
        guard validityRaw & ~XVFHardwareTelemetryValidity.known.rawValue == 0 else {
            throw XVFHardwareTelemetryProtocolError.unknownValidity(validityRaw)
        }
        // Bytes 67/74/75 were reserved-zero until firmware 1.0.5 started
        // reporting Wi-Fi link telemetry together with validity bit 11.
        let wifiLinkValid = validityRaw & (1 << 11) != 0
        if wifiLinkValid {
            let rssi = Int8(bitPattern: bytes[67])
            guard rssi <= 0, bytes[74] <= 196 else {
                throw XVFHardwareTelemetryProtocolError.wifiTelemetryOutOfRange(
                    rssi: rssi,
                    channel: bytes[74]
                )
            }
        } else {
            guard bytes[67] == 0 else {
                throw XVFHardwareTelemetryProtocolError.reservedFieldNonzero(67)
            }
            guard XVFBigEndian.readUInt16(bytes, at: 74) == 0 else {
                throw XVFHardwareTelemetryProtocolError.reservedFieldNonzero(74)
            }
        }
        let expectedCRC = XVFBigEndian.readUInt32(bytes, at: 124)
        let actualCRC = XVFCRC32C.checksum(bytes[0..<124])
        guard expectedCRC == actualCRC else {
            throw XVFHardwareTelemetryProtocolError.badCRC(
                expected: expectedCRC,
                actual: actualCRC
            )
        }
        let sampleRate = XVFBigEndian.readUInt16(bytes, at: 48)
        guard sampleRate == UInt16(XVFHardwareTelemetryV1.sampleRate) else {
            throw XVFHardwareTelemetryProtocolError.unexpectedSampleRate(
                sampleRate
            )
        }
        let period = XVFBigEndian.readUInt16(bytes, at: 50)
        guard period > 0,
              Int(period).isMultiple(
                of: XVFHardwareTelemetryV1.samplesPerAudioPacket
              ) else {
            throw XVFHardwareTelemetryProtocolError.invalidPeriod(period)
        }
        let sampleStart = XVFBigEndian.readUInt64(bytes, at: 32)
        let sampleEnd = XVFBigEndian.readUInt64(bytes, at: 40)
        guard sampleEnd > sampleStart,
              sampleStart.isMultiple(
                of: UInt64(XVFHardwareTelemetryV1.samplesPerAudioPacket)
              ),
              sampleEnd.isMultiple(
                of: UInt64(XVFHardwareTelemetryV1.samplesPerAudioPacket)
              ) else {
            throw XVFHardwareTelemetryProtocolError.invalidSampleRange(
                sampleStart,
                sampleEnd
            )
        }
        guard let speechState = XVFHardwareSpeechState(rawValue: bytes[64]) else {
            throw XVFHardwareTelemetryProtocolError.invalidSpeechState(bytes[64])
        }
        guard let speechMethod = XVFHardwareSpeechMethod(rawValue: bytes[65]) else {
            throw XVFHardwareTelemetryProtocolError.invalidSpeechMethod(bytes[65])
        }
        guard let selectedBeam = XVFBeam(rawValue: bytes[66]) else {
            throw XVFHardwareTelemetryProtocolError.invalidBeam(bytes[66])
        }
        let ratio = XVFBigEndian.readUInt16(bytes, at: 68)
        guard ratio <= 32_768 else {
            throw XVFHardwareTelemetryProtocolError.invalidVADRatio(ratio)
        }
        let pollCount = XVFBigEndian.readUInt16(bytes, at: 70)
        let activePollCount = XVFBigEndian.readUInt16(bytes, at: 72)
        guard activePollCount <= pollCount else {
            throw XVFHardwareTelemetryProtocolError.invalidVADCounts(
                pollCount,
                activePollCount
            )
        }
        let enterThreshold = XVFBigEndian.readUInt32(bytes, at: 76)
        let exitThreshold = XVFBigEndian.readUInt32(bytes, at: 80)
        let validity = XVFHardwareTelemetryValidity(rawValue: validityRaw)
        if validity.contains(.vadThresholds), enterThreshold < exitThreshold {
            throw XVFHardwareTelemetryProtocolError.invalidVADThresholds(
                enterThreshold,
                exitThreshold
            )
        }
        let doas = stride(from: 84, to: 92, by: 2).map {
            XVFBigEndian.readUInt16(bytes, at: $0)
        }
        if validity.contains(.fourBeamDoA),
           let invalid = doas.first(where: { $0 > 35_999 }) {
            throw XVFHardwareTelemetryProtocolError.invalidDoA(invalid)
        }
        let energies = stride(from: 92, to: 108, by: 4).map {
            XVFBigEndian.readUInt32(bytes, at: $0)
        }
        let packet = XVFHardwareTelemetryPacket(
            flags: XVFHardwareTelemetryFlags(rawValue: flagsRaw),
            metadataSequence: XVFBigEndian.readUInt32(bytes, at: 12),
            deviceID: XVFBigEndian.readUInt64(bytes, at: 16),
            bootID: XVFBigEndian.readUInt32(bytes, at: 24),
            producerUptimeMilliseconds: XVFBigEndian.readUInt32(bytes, at: 28),
            firstSampleIndexStart: sampleStart,
            firstSampleIndexEndExclusive: sampleEnd,
            nominalPeriodSamples: period,
            capabilities: XVFTelemetryCapabilities(
                rawValue: XVFBigEndian.readUInt32(bytes, at: 52)
            ),
            validity: validity,
            advertisedFeatures: XVFProductFeatures(
                rawValue: XVFBigEndian.readUInt32(bytes, at: 60)
            ),
            speechState: speechState,
            speechMethod: speechMethod,
            selectedBeam: selectedBeam,
            vadActiveRatioQ15: ratio,
            vadPollCount: pollCount,
            vadActivePollCount: activePollCount,
            vadEnterThreshold: enterThreshold,
            vadExitThreshold: exitThreshold,
            beamDoACentidegrees: doas,
            beamSpeechEnergy: energies,
            firmwareVersion: Array(bytes[108..<111]),
            lastXMOSStatus: bytes[111],
            i2cTransactions: XVFBigEndian.readUInt32(bytes, at: 112),
            i2cFailures: XVFBigEndian.readUInt32(bytes, at: 116),
            configuredFeatures: XVFProductFeatures(
                rawValue: XVFBigEndian.readUInt32(bytes, at: 120)
            ),
            wifiRssiDbm: wifiLinkValid && bytes[67] != 0
                ? Int8(bitPattern: bytes[67]) : nil,
            wifiChannel: wifiLinkValid && bytes[74] != 0 ? bytes[74] : nil,
            wifiSendFailureDelta: wifiLinkValid ? bytes[75] : 0
        )
        try validateAbsentFields(packet)
        return packet
    }

    public static func encodeFixture(
        _ packet: XVFHardwareTelemetryPacket
    ) throws -> Data {
        try validateShape(packet)
        var bytes = [UInt8](
            repeating: 0,
            count: XVFHardwareTelemetryV1.recordBytes
        )
        bytes.replaceSubrange(0..<4, with: XVFHardwareTelemetryV1.magic)
        bytes[4] = XVFHardwareTelemetryV1.version
        bytes[5] = XVFHardwareTelemetryV1.headerBytes
        XVFBigEndian.writeUInt16(
            UInt16(XVFHardwareTelemetryV1.recordBytes),
            to: &bytes,
            at: 6
        )
        XVFBigEndian.writeUInt32(packet.flags.rawValue, to: &bytes, at: 8)
        XVFBigEndian.writeUInt32(packet.metadataSequence, to: &bytes, at: 12)
        XVFBigEndian.writeUInt64(packet.deviceID, to: &bytes, at: 16)
        XVFBigEndian.writeUInt32(packet.bootID, to: &bytes, at: 24)
        XVFBigEndian.writeUInt32(
            packet.producerUptimeMilliseconds,
            to: &bytes,
            at: 28
        )
        XVFBigEndian.writeUInt64(
            packet.firstSampleIndexStart,
            to: &bytes,
            at: 32
        )
        XVFBigEndian.writeUInt64(
            packet.firstSampleIndexEndExclusive,
            to: &bytes,
            at: 40
        )
        XVFBigEndian.writeUInt16(
            UInt16(XVFHardwareTelemetryV1.sampleRate),
            to: &bytes,
            at: 48
        )
        XVFBigEndian.writeUInt16(packet.nominalPeriodSamples, to: &bytes, at: 50)
        XVFBigEndian.writeUInt32(packet.capabilities.rawValue, to: &bytes, at: 52)
        XVFBigEndian.writeUInt32(packet.validity.rawValue, to: &bytes, at: 56)
        XVFBigEndian.writeUInt32(
            packet.advertisedFeatures.rawValue,
            to: &bytes,
            at: 60
        )
        bytes[64] = packet.speechState.rawValue
        bytes[65] = packet.speechMethod.rawValue
        bytes[66] = packet.selectedBeam.rawValue
        if packet.validity.contains(.wifiLink) {
            bytes[67] = packet.wifiRssiDbm.map { UInt8(bitPattern: $0) } ?? 0
            bytes[74] = packet.wifiChannel ?? 0
            bytes[75] = packet.wifiSendFailureDelta
        }
        XVFBigEndian.writeUInt16(packet.vadActiveRatioQ15, to: &bytes, at: 68)
        XVFBigEndian.writeUInt16(packet.vadPollCount, to: &bytes, at: 70)
        XVFBigEndian.writeUInt16(packet.vadActivePollCount, to: &bytes, at: 72)
        XVFBigEndian.writeUInt32(packet.vadEnterThreshold, to: &bytes, at: 76)
        XVFBigEndian.writeUInt32(packet.vadExitThreshold, to: &bytes, at: 80)
        for index in 0..<4 {
            XVFBigEndian.writeUInt16(
                packet.beamDoACentidegrees[index],
                to: &bytes,
                at: 84 + index * 2
            )
            XVFBigEndian.writeUInt32(
                packet.beamSpeechEnergy[index],
                to: &bytes,
                at: 92 + index * 4
            )
        }
        bytes.replaceSubrange(108..<111, with: packet.firmwareVersion)
        bytes[111] = packet.lastXMOSStatus
        XVFBigEndian.writeUInt32(packet.i2cTransactions, to: &bytes, at: 112)
        XVFBigEndian.writeUInt32(packet.i2cFailures, to: &bytes, at: 116)
        XVFBigEndian.writeUInt32(
            packet.configuredFeatures.rawValue,
            to: &bytes,
            at: 120
        )
        XVFBigEndian.writeUInt32(
            XVFCRC32C.checksum(bytes[0..<124]),
            to: &bytes,
            at: 124
        )
        let encoded = Data(bytes)
        _ = try parse(encoded)
        return encoded
    }

    public static func crc32c(_ data: Data) -> UInt32 {
        XVFCRC32C.checksum(data)
    }

    private static func validateShape(
        _ packet: XVFHardwareTelemetryPacket
    ) throws {
        guard packet.beamDoACentidegrees.count == 4,
              packet.beamSpeechEnergy.count == 4,
              packet.firmwareVersion.count == 3 else {
            throw XVFHardwareTelemetryProtocolError.invalidFieldCount
        }
        if packet.flags.rawValue & ~XVFHardwareTelemetryFlags.known.rawValue != 0 {
            throw XVFHardwareTelemetryProtocolError.unknownFlags(
                packet.flags.rawValue
            )
        }
        if packet.validity.rawValue
            & ~XVFHardwareTelemetryValidity.known.rawValue != 0 {
            throw XVFHardwareTelemetryProtocolError.unknownValidity(
                packet.validity.rawValue
            )
        }
        if packet.validity.contains(.wifiLink),
           let rssi = packet.wifiRssiDbm, rssi > 0
                || (packet.wifiChannel ?? 0) > 196 {
            throw XVFHardwareTelemetryProtocolError.wifiTelemetryOutOfRange(
                rssi: packet.wifiRssiDbm ?? 0,
                channel: packet.wifiChannel ?? 0
            )
        }
        guard packet.nominalPeriodSamples > 0,
              Int(packet.nominalPeriodSamples).isMultiple(
                of: XVFHardwareTelemetryV1.samplesPerAudioPacket
              ) else {
            throw XVFHardwareTelemetryProtocolError.invalidPeriod(
                packet.nominalPeriodSamples
            )
        }
        guard packet.firstSampleIndexEndExclusive
                > packet.firstSampleIndexStart,
              packet.firstSampleIndexStart.isMultiple(
                of: UInt64(XVFHardwareTelemetryV1.samplesPerAudioPacket)
              ),
              packet.firstSampleIndexEndExclusive.isMultiple(
                of: UInt64(XVFHardwareTelemetryV1.samplesPerAudioPacket)
              ) else {
            throw XVFHardwareTelemetryProtocolError.invalidSampleRange(
                packet.firstSampleIndexStart,
                packet.firstSampleIndexEndExclusive
            )
        }
        guard packet.vadActiveRatioQ15 <= 32_768 else {
            throw XVFHardwareTelemetryProtocolError.invalidVADRatio(
                packet.vadActiveRatioQ15
            )
        }
        guard packet.vadActivePollCount <= packet.vadPollCount else {
            throw XVFHardwareTelemetryProtocolError.invalidVADCounts(
                packet.vadPollCount,
                packet.vadActivePollCount
            )
        }
        if packet.validity.contains(.fourBeamDoA),
           let invalid = packet.beamDoACentidegrees.first(
            where: { $0 > 35_999 }
           ) {
            throw XVFHardwareTelemetryProtocolError.invalidDoA(invalid)
        }
        if packet.validity.contains(.vadThresholds),
           packet.vadEnterThreshold < packet.vadExitThreshold {
            throw XVFHardwareTelemetryProtocolError.invalidVADThresholds(
                packet.vadEnterThreshold,
                packet.vadExitThreshold
            )
        }
        try validateAbsentFields(packet)
    }

    private static func validateAbsentFields(
        _ packet: XVFHardwareTelemetryPacket
    ) throws {
        if !packet.validity.contains(.firmwareVersion),
           packet.firmwareVersion != [0, 0, 0] {
            throw XVFHardwareTelemetryProtocolError.invalidAbsentField(
                "firmwareVersion"
            )
        }
        if !packet.validity.contains(.fourBeamDoA),
           packet.beamDoACentidegrees.contains(where: { $0 != 0 }) {
            throw XVFHardwareTelemetryProtocolError.invalidAbsentField(
                "fourBeamDoA"
            )
        }
        if !packet.validity.contains(.fourBeamSpeechEnergy),
           packet.beamSpeechEnergy.contains(where: { $0 != 0 }) {
            throw XVFHardwareTelemetryProtocolError.invalidAbsentField(
                "fourBeamSpeechEnergy"
            )
        }
        if !packet.validity.contains(.wifiLink),
           packet.wifiRssiDbm != nil
                || packet.wifiChannel != nil
                || packet.wifiSendFailureDelta != 0 {
            throw XVFHardwareTelemetryProtocolError.invalidAbsentField(
                "wifiLink"
            )
        }
        if !packet.validity.contains(.speechState),
           packet.speechState != .unknown
                || packet.speechMethod != .none
                || packet.selectedBeam != .unknown {
            throw XVFHardwareTelemetryProtocolError.invalidAbsentField(
                "speechState"
            )
        }
        if packet.validity.contains(.speechState),
           packet.speechState == .unknown || packet.speechMethod == .none {
            throw XVFHardwareTelemetryProtocolError.invalidAbsentField(
                "speechState.valid"
            )
        }
        if !packet.validity.contains(.vadCounts),
           packet.vadActiveRatioQ15 != 0
                || packet.vadPollCount != 0
                || packet.vadActivePollCount != 0 {
            throw XVFHardwareTelemetryProtocolError.invalidAbsentField(
                "vadCounts"
            )
        }
        if !packet.validity.contains(.vadThresholds),
           packet.vadEnterThreshold != 0 || packet.vadExitThreshold != 0 {
            throw XVFHardwareTelemetryProtocolError.invalidAbsentField(
                "vadThresholds"
            )
        }
        if !packet.validity.contains(.muteState),
           packet.flags.contains(.hardwareMuted) {
            throw XVFHardwareTelemetryProtocolError.invalidAbsentField(
                "muteState"
            )
        }
        if !packet.validity.contains(.configuredFeatures),
           !packet.configuredFeatures.isEmpty {
            throw XVFHardwareTelemetryProtocolError.invalidAbsentField(
                "configuredFeatures"
            )
        }
        if !packet.validity.contains(.xmosStatus),
           packet.lastXMOSStatus != 0 {
            throw XVFHardwareTelemetryProtocolError.invalidAbsentField(
                "xmosStatus"
            )
        }
        if !packet.validity.contains(.i2cCounters),
           packet.i2cTransactions != 0 || packet.i2cFailures != 0 {
            throw XVFHardwareTelemetryProtocolError.invalidAbsentField(
                "i2cCounters"
            )
        }
    }
}
