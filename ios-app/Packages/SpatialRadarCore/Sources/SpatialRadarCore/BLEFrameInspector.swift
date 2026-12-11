import Foundation

// MARK: - Byte-Level Decoded BLE Field

public struct BLEDecodedField: Sendable, Equatable, Identifiable {
    public var id: String { "\(byteRange)-\(label)-\(value)" }
    public let byteRange: String
    public let label: String
    public let value: String
    public let explanation: String

    public init(byteRange: String, label: String, value: String, explanation: String) {
        self.byteRange = byteRange
        self.label = label
        self.value = value
        self.explanation = explanation
    }
}

// MARK: - Complete Global Frame Inspection Result

public struct InspectedBLEFrame: Sendable, Equatable {
    public let summaryTitle: String
    public let isVerifiedTracker: Bool
    public let isKnownNonTracker: Bool
    public let totalManufacturerBytes: Int
    public let indexedHexDump: String?
    public let asciiPreview: String?
    public let companyLabel: String?
    public let decodedFields: [BLEDecodedField]
    public let rawDictionaryLines: [(key: String, value: String)]

    public init(
        summaryTitle: String,
        isVerifiedTracker: Bool,
        isKnownNonTracker: Bool,
        totalManufacturerBytes: Int,
        indexedHexDump: String?,
        asciiPreview: String?,
        companyLabel: String?,
        decodedFields: [BLEDecodedField],
        rawDictionaryLines: [(key: String, value: String)]
    ) {
        self.summaryTitle = summaryTitle
        self.isVerifiedTracker = isVerifiedTracker
        self.isKnownNonTracker = isKnownNonTracker
        self.totalManufacturerBytes = totalManufacturerBytes
        self.indexedHexDump = indexedHexDump
        self.asciiPreview = asciiPreview
        self.companyLabel = companyLabel
        self.decodedFields = decodedFields
        self.rawDictionaryLines = rawDictionaryLines
    }

    public static func == (lhs: InspectedBLEFrame, rhs: InspectedBLEFrame) -> Bool {
        guard lhs.summaryTitle == rhs.summaryTitle,
              lhs.isVerifiedTracker == rhs.isVerifiedTracker,
              lhs.isKnownNonTracker == rhs.isKnownNonTracker,
              lhs.totalManufacturerBytes == rhs.totalManufacturerBytes,
              lhs.indexedHexDump == rhs.indexedHexDump,
              lhs.asciiPreview == rhs.asciiPreview,
              lhs.companyLabel == rhs.companyLabel,
              lhs.decodedFields == rhs.decodedFields,
              lhs.rawDictionaryLines.count == rhs.rawDictionaryLines.count else {
            return false
        }
        for (lPair, rPair) in zip(lhs.rawDictionaryLines, rhs.rawDictionaryLines) {
            if lPair.key != rPair.key || lPair.value != rPair.value {
                return false
            }
        }
        return true
    }
}

// MARK: - Pure Swift 6 BLE Protocol & Byte-by-Byte Inspector

public enum BLEFrameInspector {
    public static func inspect(_ packet: BLEAdvertisementPacket) -> InspectedBLEFrame {
        let summaryTitle = BLEManufacturerParser.describeFrame(packet)
        let isTracker = BLEManufacturerParser.isVerifiedTrackerSignature(packet)
        let isNonTracker = BLEManufacturerParser.isKnownNonTrackerDevice(packet)

        var fields: [BLEDecodedField] = []

        // 1. Radio & Link-Layer Metadata
        fields.append(
            BLEDecodedField(
                byteRange: "Radio",
                label: "Puissance reçue (RSSI)",
                value: String(format: "%.0f dBm", packet.rssi),
                explanation: TrackerSignalEvent.describeProximityZone(smoothedRSSI: packet.rssi)
            )
        )

        if let connectable = packet.isConnectable {
            fields.append(
                BLEDecodedField(
                    byteRange: "PDU",
                    label: "Connexion GATT acceptée",
                    value: connectable ? "Oui (ADV_IND)" : "Non (Balise pure ADV_NONCONN_IND)",
                    explanation: connectable
                        ? "L'appareil accepte une connexion Bluetooth (appairage, configuration ou commande bip)."
                        : "L'appareil diffuse uniquement une balise unidirectionnelle sans connexion possible."
                )
            )
        }

        if let tx = packet.txPowerLevel {
            fields.append(
                BLEDecodedField(
                    byteRange: "AD 0x0A",
                    label: "Puissance d'émission (TxPower)",
                    value: "\(tx) dBm",
                    explanation: "Puissance radio déclarée par l'antenne de l'émetteur."
                )
            )
        }

        if let name = packet.localName, !name.isEmpty {
            fields.append(
                BLEDecodedField(
                    byteRange: "AD 0x09",
                    label: "Nom diffusé (Local Name)",
                    value: name,
                    explanation: "Nom lisible diffusé en clair dans l'annonce Bluetooth (\(name.utf8.count) octets)."
                )
            )
        }

        // 2. GATT Services & Service Data (AD 0x03 / 0x07 / 0x16)
        for service in packet.serviceUUIDs {
            fields.append(
                BLEDecodedField(
                    byteRange: "AD 0x03",
                    label: "Service GATT annoncé",
                    value: service,
                    explanation: explainServiceUUID(service)
                )
            )
        }

        for solicited in packet.solicitedServiceUUIDs {
            fields.append(
                BLEDecodedField(
                    byteRange: "AD 0x14",
                    label: "Service sollicité",
                    value: solicited,
                    explanation: explainServiceUUID(solicited)
                )
            )
        }

        for key in packet.serviceDataHex.keys.sorted() {
            let hex = packet.serviceDataHex[key] ?? ""
            let byteCount = hex.replacingOccurrences(of: " ", with: "").count / 2
            fields.append(
                BLEDecodedField(
                    byteRange: "AD 0x16",
                    label: "Données Service [\(key)] (\(byteCount) oct.)",
                    value: hex,
                    explanation: explainServiceData(serviceUUID: key, hexValue: hex)
                )
            )
        }

        // 3. Manufacturer Data (AD 0xFF) Byte-by-Byte Breakdown
        let mfgBytes = packet.manufacturerData.map([UInt8].init) ?? []
        let indexedDump = formatIndexedHexDump(mfgBytes)
        let asciiStr = formatASCIIPreview(mfgBytes)
        var companyLabel: String?

        if mfgBytes.count >= 2 {
            let companyID = UInt16(mfgBytes[0]) | (UInt16(mfgBytes[1]) << 8)
            let resolvedCompany = lookupCompanyName(companyID)
            companyLabel = resolvedCompany

            fields.append(
                BLEDecodedField(
                    byteRange: "Octets [0..1]",
                    label: "Constructeur (Company ID)",
                    value: String(format: "0x%04X (%02X %02X) — %@", companyID, mfgBytes[0], mfgBytes[1], resolvedCompany),
                    explanation: companyID == DecodedManufacturerSignature.appleCompanyID
                        ? "En-tête officiel Apple utilisé par le réseau Localiser (Find My) et les appareils Apple."
                        : "Identifiant constructeur Bluetooth SIG enregistré dans la trame 0xFF."
                )
            )

            if companyID == DecodedManufacturerSignature.appleCompanyID {
                fields.append(contentsOf: decodeAppleTLVSubBlocks(mfgBytes))
            } else if mfgBytes.count > 2 {
                let payloadSlice = Array(mfgBytes[2...])
                let payloadHex = payloadSlice.map { String(format: "%02X", $0) }.joined(separator: " ")
                fields.append(
                    BLEDecodedField(
                        byteRange: "Octets [2..\(mfgBytes.count - 1)]",
                        label: "Charge utile constructeur (\(payloadSlice.count) octets)",
                        value: payloadHex,
                        explanation: "Données binaires propres au constructeur \(resolvedCompany)."
                    )
                )
            }
        }

        // 4. Complete Raw CoreBluetooth Dictionary Dump
        var rawLines: [(key: String, value: String)] = []
        if !packet.rawAdvertisementEntries.isEmpty {
            for key in packet.rawAdvertisementEntries.keys.sorted() {
                rawLines.append((key: key, value: packet.rawAdvertisementEntries[key] ?? ""))
            }
        } else {
            // Reconstruct deterministic dictionary summary when built synthetically in unit tests
            if let name = packet.localName {
                rawLines.append((key: "kCBAdvDataLocalName", value: name))
            }
            if let connectable = packet.isConnectable {
                rawLines.append((key: "kCBAdvDataIsConnectable", value: connectable ? "1 (true)" : "0 (false)"))
            }
            if let hex = packet.rawManufacturerHex {
                rawLines.append((key: "kCBAdvDataManufacturerData", value: "<\(hex)> (\(mfgBytes.count) octets)"))
            }
            if !packet.serviceUUIDs.isEmpty {
                rawLines.append((key: "kCBAdvDataServiceUUIDs", value: "[\(packet.serviceUUIDs.joined(separator: ", "))]"))
            }
            if !packet.serviceDataHex.isEmpty {
                for key in packet.serviceDataHex.keys.sorted() {
                    rawLines.append((key: "kCBAdvDataServiceData[\(key)]", value: "<\(packet.serviceDataHex[key] ?? "")>"))
                }
            }
        }

        return InspectedBLEFrame(
            summaryTitle: summaryTitle,
            isVerifiedTracker: isTracker,
            isKnownNonTracker: isNonTracker,
            totalManufacturerBytes: mfgBytes.count,
            indexedHexDump: indexedDump,
            asciiPreview: asciiStr,
            companyLabel: companyLabel,
            decodedFields: fields,
            rawDictionaryLines: rawLines
        )
    }

    // MARK: - Apple TLV & Find My 0x12 Decoder

    private static func decodeAppleTLVSubBlocks(_ bytes: [UInt8]) -> [BLEDecodedField] {
        guard bytes.count >= 3 else { return [] }
        var decoded: [BLEDecodedField] = []
        var cursor = 2

        while cursor < bytes.count {
            let subType = bytes[cursor]
            guard (cursor + 1) < bytes.count else {
                decoded.append(
                    BLEDecodedField(
                        byteRange: "Octet [\(cursor)]",
                        label: "Type sous-trame Apple",
                        value: String(format: "0x%02X", subType),
                        explanation: explainAppleSubType(subType)
                    )
                )
                break
            }

            let declaredLength = Int(bytes[cursor + 1])
            let valueStart = cursor + 2
            let availableLength = max(0, bytes.count - valueStart)
            let actualLength = min(declaredLength, availableLength)
            let valueEndExclusive = valueStart + actualLength
            let subPayload = actualLength > 0 ? Array(bytes[valueStart..<valueEndExclusive]) : []

            decoded.append(
                BLEDecodedField(
                    byteRange: "Octets [\(cursor)..\(cursor + 1)]",
                    label: "En-tête TLV Apple",
                    value: String(format: "Type 0x%02X • Longueur %d oct. (0x%02X)", subType, declaredLength, declaredLength),
                    explanation: explainAppleSubType(subType)
                )
            )

            if subType == DecodedManufacturerSignature.findMyOfflineFindingType {
                decoded.append(
                    contentsOf: decodeFindMyOfflineFindingPayload(
                        subPayload,
                        baseOffset: valueStart,
                        declaredLength: declaredLength
                    )
                )
            } else if !subPayload.isEmpty {
                let hex = subPayload.map { String(format: "%02X", $0) }.joined(separator: " ")
                decoded.append(
                    BLEDecodedField(
                        byteRange: "Octets [\(valueStart)..\(valueEndExclusive - 1)]",
                        label: String(format: "Données sous-trame 0x%02X", subType),
                        value: hex,
                        explanation: explainAppleSubType(subType)
                    )
                )
            }

            if actualLength == 0 {
                break
            }
            cursor = valueEndExclusive
        }

        return decoded
    }

    private static func decodeFindMyOfflineFindingPayload(
        _ payload: [UInt8],
        baseOffset: Int,
        declaredLength: Int
    ) -> [BLEDecodedField] {
        guard !payload.isEmpty else { return [] }
        var fields: [BLEDecodedField] = []

        // Byte 0 of Find My 0x12 payload = Status & Battery byte
        let statusByte = payload[0]
        let batteryBits = (statusByte >> 6) & 0x03
        let batteryText: String = {
            switch batteryBits {
            case 0b00: return "Batterie Pleine (00)"
            case 0b01: return "Batterie Moyenne (01)"
            case 0b10: return "Batterie Faible (10)"
            default:   return "Batterie Critique (11)"
            }
        }()
        let binaryStatus = String(statusByte, radix: 2).leftPadded(toLength: 8, with: "0")

        fields.append(
            BLEDecodedField(
                byteRange: "Octet [\(baseOffset)]",
                label: "Statut Tracker & Batterie",
                value: String(format: "0x%02X (0b%@) → %@", statusByte, binaryStatus, batteryText),
                explanation: "Les bits 7..6 indiquent l'état de la pile CR2032 du tracker ; les bits 5..0 indiquent l'état d'activité Find My."
            )
        )

        if declaredLength <= 4 && payload.count >= 2 {
            // Nearby mode (typically 2 bytes: [status, hint])
            let hintHex = payload.dropFirst().map { String(format: "%02X", $0) }.joined(separator: " ")
            fields.append(
                BLEDecodedField(
                    byteRange: "Octet [\(baseOffset + 1)]",
                    label: "Indice propriétaire (Mode Nearby)",
                    value: "0x\(hintHex)",
                    explanation: "Mode Nearby : le tracker sait que l'appareil propriétaire est proche et masque sa clé publique complète pour économiser la pile."
                )
            )
        } else if payload.count > 1 {
            // Separated mode (typically 25 bytes: [status, 22-byte P-224 key, keyMSB, hint])
            let keyEnd = min(payload.count, 23)
            let keyBytes = Array(payload[1..<keyEnd])
            let keyHex = keyBytes.map { String(format: "%02X", $0) }.joined(separator: " ")
            fields.append(
                BLEDecodedField(
                    byteRange: "Octets [\(baseOffset + 1)..\(baseOffset + keyEnd - 1)]",
                    label: "Clé publique tournante Find My (\(keyBytes.count) oct.)",
                    value: keyHex,
                    explanation: "Identifiant cryptographique éphémère P-224 du tracker (tourne périodiquement avec l'adresse MAC)."
                )
            )

            if payload.count >= 24 {
                fields.append(
                    BLEDecodedField(
                        byteRange: "Octet [\(baseOffset + 23)]",
                        label: "Bits supérieurs de clé (Key MSB)",
                        value: String(format: "0x%02X", payload[23]),
                        explanation: "Complément de poids fort de la clé publique P-224."
                    )
                )
            }

            if payload.count >= 25 {
                fields.append(
                    BLEDecodedField(
                        byteRange: "Octet [\(baseOffset + 24)]",
                        label: "Octet Hint",
                        value: String(format: "0x%02X", payload[24]),
                        explanation: "Indice dérivé de l'adresse MAC aléatoire courante."
                    )
                )
            }
        }

        return fields
    }

    // MARK: - Formatting & Lookup Helpers

    public static func formatIndexedHexDump(_ bytes: [UInt8]) -> String? {
        guard !bytes.isEmpty else { return nil }
        var lines: [String] = []
        let strideSize = 8
        var index = 0
        while index < bytes.count {
            let end = min(index + strideSize, bytes.count)
            let chunk = bytes[index..<end]
            let hexPart = chunk.map { String(format: "%02X", $0) }.joined(separator: " ")
            let asciiPart = chunk.map { ($0 >= 0x20 && $0 <= 0x7E) ? String(UnicodeScalar($0)) : "." }.joined()
            lines.append(String(format: "[%02d..%02d] %-23@ |%@|", index, end - 1, hexPart as NSString, asciiPart))
            index += strideSize
        }
        return lines.joined(separator: "\n")
    }

    public static func formatASCIIPreview(_ bytes: [UInt8]) -> String? {
        guard !bytes.isEmpty else { return nil }
        return bytes.map { ($0 >= 0x20 && $0 <= 0x7E) ? String(UnicodeScalar($0)) : "." }.joined()
    }

    public static func lookupCompanyName(_ companyID: UInt16) -> String {
        switch companyID {
        case 0x004C: return "Apple Inc. (Find My / Continuity)"
        case 0x0059: return "Nordic Semiconductor ASA"
        case 0x0211: return "Telink Semiconductor"
        case 0x05D6: return "Zhuhai Jieli Technology"
        case 0x0006: return "Microsoft"
        case 0x00E0: return "Google"
        case 0x0075: return "Samsung Electronics"
        case 0x0087: return "Garmin International"
        case 0x0157: return "Anhui Huami / Zepp"
        case 0x0046: return "MediaTek Inc."
        case 0x000D: return "Texas Instruments"
        case 0x005D: return "Realtek Semiconductor"
        default:     return String(format: "Constructeur BLE 0x%04X", companyID)
        }
    }

    public static func explainAppleSubType(_ subType: UInt8) -> String {
        switch subType {
        case 0x12:
            return "Protocole Apple Find My « Offline Finding » utilisé par les AirTags et trackers tiers certifiés (type UGREEN FineTrack)."
        case 0x19:
            return "Protocole d'action/appairage d'accessoire compatible Apple Find My."
        case 0x07:
            return "Protocole d'appairage de proximité Apple (accessoires / audio / trackers)."
        case 0x02:
            return "Balise de localisation standard Apple iBeacon (UUID + Major + Minor + TxPower)."
        case 0x10:
            return "Apple Continuity « Nearby Info » émis par un Mac, iPhone, iPad ou Apple Watch (état écran/activité) — CE N'EST PAS UN TRACKER."
        case 0x0C:
            return "Apple Continuity « Handoff » émis par un Mac, iPhone ou iPad — CE N'EST PAS UN TRACKER."
        case 0x09, 0x0A:
            return "Diffusion Apple AirPlay (Mac / Apple TV / HomePod) — CE N'EST PAS UN TRACKER."
        case 0x05:
            return "Découverte Apple AirDrop (iPhone / Mac) — CE N'EST PAS UN TRACKER."
        case 0x0F:
            return "Apple Continuity « Nearby Action » (partage Wi-Fi / configuration iOS) — CE N'EST PAS UN TRACKER."
        case 0x16:
            return "Partage de connexion / Continuity Apple — CE N'EST PAS UN TRACKER."
        default:
            return String(format: "Sous-protocole propriétaire Apple (type 0x%02X).", subType)
        }
    }

    public static func explainServiceUUID(_ uuid: String) -> String {
        let upper = uuid.uppercased()
        if upper == "FD44" {
            return "Service officiel Apple Find My Network (0xFD44) : utilisé par les trackers UGREEN FineTrack pour l'appairage, l'identification et la sonnerie."
        }
        if upper == "FCB2" {
            return "Service standard DULT (0xFCB2 — Detecting Unwanted Location Trackers) : identifie officiellement un tracker de localisation."
        }
        if upper == "FEAA" {
            return "Service de balise de proximité Google Eddystone (0xFEAA)."
        }
        if upper == "1802" {
            return "Service Bluetooth « Immediate Alert / Find Me » (0x1802) permettant de faire sonner un porte-clés Bluetooth."
        }
        if upper == "180F" {
            return "Service standard Bluetooth de niveau de batterie (0x180F)."
        }
        if upper == "180A" {
            return "Service standard d'informations sur l'appareil (modèle, firmware, fabricant — 0x180A)."
        }
        if upper == "180D" || upper.hasPrefix("6108") || upper.hasPrefix("FD4B") {
            return "Service capteur cardiaque / bracelet connecté WHOOP (NON-TRACKER)."
        }
        if upper == "1812" {
            return "Clavier / Souris Bluetooth HID (NON-TRACKER)."
        }
        if upper == "FE2C" {
            return "Service Google Fast Pair / Find Hub (0xFE2C) : mode découvrable multi-réseaux des trackers compatibles (dont UGREEN Finder Pro)."
        }
        return "Service GATT Bluetooth annoncé par le périphérique."
    }

    private static func explainServiceData(serviceUUID: String, hexValue: String) -> String {
        let upper = serviceUUID.uppercased()
        let compactHex = hexValue.replacingOccurrences(of: " ", with: "").uppercased()
        if upper == "FE2C" {
            if compactHex == BLEManufacturerParser.ugreenFinderProFastPairModelID {
                return "Model ID officiel 24-bit 0x00BFA7 = Tracker « UGREEN Finder Pro » certifié (mode découvrable)."
            }
            return "Identifiant de modèle 24-bit Google Fast Pair / Find Hub (0x\(compactHex))."
        }
        if upper == "FD44" {
            return "Charge utile du service Apple Find My Network (état d'appairage / version protocole du tracker)."
        }
        if upper == "FCB2" {
            return "Charge utile DULT (catégorie d'accessoire tracker et drapeaux anti-pistage)."
        }
        return "Octets bruts associés au service GATT \(upper)."
    }
}

private extension String {
    func leftPadded(toLength targetLength: Int, with padCharacter: Character) -> String {
        guard count < targetLength else { return self }
        return String(repeating: padCharacter, count: targetLength - count) + self
    }
}

// MARK: - Global Live BLE Frame Sniffer (Pre- & Post-Pairing Inspection)

public enum GlobalBLESnifferFilter: String, Sendable, Equatable, CaseIterable {
    case ugreenFinderProOnly = "UGREEN Finder Pro"
    case trackersOnly = "Trackers Find My"
    case nearbyWithoutWearables = "Proches (hors WHOOP)"
    case unfilteredAll = "Tout (Brut)"
}

public struct SniffedBLEFrameRecord: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let sequenceNumber: Int
    public let receivedAt: Date
    public let packet: BLEAdvertisementPacket
    public let shortID: String
    public let deltaSeconds: TimeInterval?
    public let frameCountForEmitter: Int
    public let inspected: InspectedBLEFrame

    public init(
        id: UUID = UUID(),
        sequenceNumber: Int,
        receivedAt: Date,
        packet: BLEAdvertisementPacket,
        deltaSeconds: TimeInterval?,
        frameCountForEmitter: Int,
        inspected: InspectedBLEFrame
    ) {
        self.id = id
        self.sequenceNumber = sequenceNumber
        self.receivedAt = receivedAt
        self.packet = packet
        self.shortID = BLEManufacturerParser.formatShortHardwareID(packet.peripheralID)
        self.deltaSeconds = deltaSeconds
        self.frameCountForEmitter = frameCountForEmitter
        self.inspected = inspected
    }
}

public struct BLEGlobalPacketSniffer: Sendable {
    public var filter: GlobalBLESnifferFilter
    public var minimumRSSI: Double

    public private(set) var totalValidFramesSeen: Int = 0
    public private(set) var blockedWearableAndMacFrames: Int = 0

    private var sequenceCounter: Int = 0
    private var lastSeenByEmitter: [UUID: TimeInterval] = [:]
    private var countByEmitter: [UUID: Int] = [:]
    private var latestRecordByEmitter: [UUID: SniffedBLEFrameRecord] = [:]

    public init(
        filter: GlobalBLESnifferFilter = .nearbyWithoutWearables,
        minimumRSSI: Double = -80.0
    ) {
        self.filter = filter
        self.minimumRSSI = minimumRSSI
    }

    public mutating func reset() {
        totalValidFramesSeen = 0
        blockedWearableAndMacFrames = 0
        sequenceCounter = 0
        lastSeenByEmitter.removeAll()
        countByEmitter.removeAll()
        latestRecordByEmitter.removeAll()
    }

    public var activeEmitterSummaries: [SniffedBLEFrameRecord] {
        latestRecordByEmitter.values.sorted { lhs, rhs in
            if lhs.inspected.isVerifiedTracker != rhs.inspected.isVerifiedTracker {
                return lhs.inspected.isVerifiedTracker && !rhs.inspected.isVerifiedTracker
            }
            return lhs.packet.rssi > rhs.packet.rssi
        }
    }

    public mutating func ingest(
        _ packet: BLEAdvertisementPacket,
        receivedAt: Date = Date()
    ) -> SniffedBLEFrameRecord? {
        guard packet.isValidSignal else { return nil }
        totalValidFramesSeen += 1

        let isNonTracker = BLEManufacturerParser.isKnownNonTrackerDevice(packet)
        if isNonTracker {
            blockedWearableAndMacFrames += 1
        }

        guard packet.rssi >= minimumRSSI else { return nil }

        switch filter {
        case .ugreenFinderProOnly:
            guard BLEManufacturerParser.isUGREENFinderPro(packet) else { return nil }
        case .trackersOnly:
            guard BLEManufacturerParser.isVerifiedTrackerSignature(packet) else { return nil }
        case .nearbyWithoutWearables:
            guard !isNonTracker else { return nil }
        case .unfilteredAll:
            break
        }

        sequenceCounter += 1
        let emitterID = packet.peripheralID
        let delta = lastSeenByEmitter[emitterID].flatMap { prev in
            packet.timestamp >= prev ? (packet.timestamp - prev) : nil
        }
        lastSeenByEmitter[emitterID] = packet.timestamp
        let emitterCount = (countByEmitter[emitterID] ?? 0) + 1
        countByEmitter[emitterID] = emitterCount

        let inspected = BLEFrameInspector.inspect(packet)
        let record = SniffedBLEFrameRecord(
            sequenceNumber: sequenceCounter,
            receivedAt: receivedAt,
            packet: packet,
            deltaSeconds: delta,
            frameCountForEmitter: emitterCount,
            inspected: inspected
        )
        latestRecordByEmitter[emitterID] = record
        return record
    }
}
