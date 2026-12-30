import Foundation
import CryptoKit

// MARK: - InnerTube Client Profiles (Ported from Convx YouTubeClient.kt)

public struct InnerTubeClientProfile: Sendable {
    public let clientName: String
    public let clientVersion: String
    public let clientId: String
    public let userAgent: String
    public let osName: String?
    public let osVersion: String?
    public let deviceMake: String?
    public let deviceModel: String?
    public let androidSdkVersion: String?
    public let loginSupported: Bool
    public let isEmbedded: Bool
    public let host: String

    public static let webUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0"
    public static let musicOrigin = "https://music.youtube.com"
    public static let musicReferer = "https://music.youtube.com/"

    public static let webRemix = InnerTubeClientProfile(
        clientName: "WEB_REMIX",
        clientVersion: "1.20260213.01.00",
        clientId: "67",
        userAgent: webUserAgent,
        osName: nil, osVersion: nil, deviceMake: nil, deviceModel: nil, androidSdkVersion: nil,
        loginSupported: true, isEmbedded: false, host: "music.youtube.com"
    )

    /// Primary fast ad-free stream client verified returning direct audio/mp4 (AAC 128/256k) with HTTP 206 range support
    public static let ios = InnerTubeClientProfile(
        clientName: "IOS",
        clientVersion: "21.03.1",
        clientId: "5",
        userAgent: "com.google.ios.youtube/21.03.1 (iPhone16,2; U; CPU iOS 18_2 like Mac OS X;)",
        osName: "iOS", osVersion: "18.2.22C152", deviceMake: "Apple", deviceModel: "iPhone16,2", androidSdkVersion: nil,
        loginSupported: false, isEmbedded: false, host: "music.youtube.com"
    )

    public static let ipados = InnerTubeClientProfile(
        clientName: "IOS",
        clientVersion: "21.03.3",
        clientId: "5",
        userAgent: "com.google.ios.youtube/21.03.3 (iPad7,6; U; CPU iPadOS 17_7_10 like Mac OS X; en-US)",
        osName: "iPadOS", osVersion: "17.7.10.21H450", deviceMake: "Apple", deviceModel: "iPad7,6", androidSdkVersion: nil,
        loginSupported: false, isEmbedded: false, host: "music.youtube.com"
    )

    public static let iosWebHost = InnerTubeClientProfile(
        clientName: "IOS",
        clientVersion: "21.03.1",
        clientId: "5",
        userAgent: "com.google.ios.youtube/21.03.1 (iPhone16,2; U; CPU iOS 18_2 like Mac OS X;)",
        osName: "iOS", osVersion: "18.2.22C152", deviceMake: "Apple", deviceModel: "iPhone16,2", androidSdkVersion: nil,
        loginSupported: false, isEmbedded: false, host: "www.youtube.com"
    )

    public static let androidVR143 = InnerTubeClientProfile(
        clientName: "ANDROID_VR",
        clientVersion: "1.43.32",
        clientId: "28",
        userAgent: "com.google.android.apps.youtube.vr.oculus/1.43.32 (Linux; U; Android 12; en_US; Oculus Quest 3; Build/SQ3A.220605.009.A1; Cronet/107.0.5284.2)",
        osName: "Android", osVersion: "12", deviceMake: "Oculus", deviceModel: "Quest 3", androidSdkVersion: "32",
        loginSupported: false, isEmbedded: false, host: "music.youtube.com"
    )

    public static let androidVR161 = InnerTubeClientProfile(
        clientName: "ANDROID_VR",
        clientVersion: "1.61.48",
        clientId: "28",
        userAgent: "com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 12; en_US; Oculus Quest 3; Build/SQ3A.220605.009.A1; Cronet/132.0.6808.3)",
        osName: "Android", osVersion: "12", deviceMake: "Oculus", deviceModel: "Quest 3", androidSdkVersion: "32",
        loginSupported: false, isEmbedded: false, host: "www.youtube.com"
    )

    public static let androidVR165 = InnerTubeClientProfile(
        clientName: "ANDROID_VR",
        clientVersion: "1.65.10",
        clientId: "28",
        userAgent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
        osName: "Android", osVersion: "12L", deviceMake: "Oculus", deviceModel: "Quest 3", androidSdkVersion: "32",
        loginSupported: false, isEmbedded: false, host: "music.youtube.com"
    )

    public static let visionOS = InnerTubeClientProfile(
        clientName: "VISIONOS",
        clientVersion: "0.1",
        clientId: "101",
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
        osName: "visionOS", osVersion: "1.3.21O771", deviceMake: "Apple", deviceModel: "RealityDevice14,1", androidSdkVersion: nil,
        loginSupported: false, isEmbedded: false, host: "music.youtube.com"
    )

    public static let tvEmbedded = InnerTubeClientProfile(
        clientName: "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
        clientVersion: "2.0",
        clientId: "85",
        userAgent: "Mozilla/5.0 (PlayStation; PlayStation 4/12.02) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.4 Safari/605.1.15",
        osName: nil, osVersion: nil, deviceMake: nil, deviceModel: nil, androidSdkVersion: nil,
        loginSupported: true, isEmbedded: true, host: "www.youtube.com"
    )

    public static let androidNoSDK = InnerTubeClientProfile(
        clientName: "ANDROID",
        clientVersion: "21.03.38",
        clientId: "3",
        userAgent: "com.google.android.youtube/21.03.38 (Linux; U; Android 14) gzip",
        osName: "Android", osVersion: "14", deviceMake: nil, deviceModel: nil, androidSdkVersion: "34",
        loginSupported: false, isEmbedded: false, host: "www.youtube.com"
    )

    public static let visionOSWebHost = InnerTubeClientProfile(
        clientName: "VISIONOS",
        clientVersion: "0.1",
        clientId: "101",
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
        osName: "visionOS", osVersion: "1.3.21O771", deviceMake: "Apple", deviceModel: "RealityDevice14,1", androidSdkVersion: nil,
        loginSupported: false, isEmbedded: false, host: "www.youtube.com"
    )

    public static let streamChain: [InnerTubeClientProfile] = [
        .visionOS,
        .visionOSWebHost,
        .androidVR165,
        .androidVR143,
        .androidVR161,
        .ios,
        .ipados,
        .iosWebHost,
        .tvEmbedded,
        .androidNoSDK
    ]

    public func contextDictionary(gl: String, hl: String, visitorData: String?, dataSyncId: String?, embedVideoId: String? = nil) -> [String: Any] {
        var clientDict: [String: Any] = [
            "clientName": clientName,
            "clientVersion": clientVersion,
            "gl": gl,
            "hl": hl
        ]
        if let osName { clientDict["osName"] = osName }
        if let osVersion { clientDict["osVersion"] = osVersion }
        if let deviceMake { clientDict["deviceMake"] = deviceMake }
        if let deviceModel { clientDict["deviceModel"] = deviceModel }
        if let androidSdkVersion { clientDict["androidSdkVersion"] = androidSdkVersion }
        if let visitorData, !visitorData.isEmpty { clientDict["visitorData"] = visitorData }

        var ctx: [String: Any] = ["client": clientDict]
        if loginSupported, let dataSyncId, !dataSyncId.isEmpty {
            let cleanId = dataSyncId.components(separatedBy: "||").first ?? dataSyncId
            ctx["user"] = ["onBehalfOfUser": cleanId]
        }
        if isEmbedded, let vid = embedVideoId {
            ctx["thirdParty"] = ["embedUrl": "https://www.youtube.com/watch?v=\(vid)"]
        }
        return ctx
    }
}

// MARK: - SAPISIDHASH Auth Helper (Ported from SessionAuthorization.kt)

public enum YouTubeAuthSigner {
    public static func sanitizeCookieString(_ cookieString: String) -> String {
        // Deduplicate cookie names keeping the last value (youtube.com overrides google.com in WKHTTPCookieStore)
        var orderedKeys: [String] = []
        var map: [String: String] = [:]
        for part in cookieString.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            let val = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            if map[key] == nil { orderedKeys.append(key) }
            map[key] = val
        }
        return orderedKeys.compactMap { k in map[k].map { "\(k)=\($0)" } }.joined(separator: "; ")
    }

    public static func parseCookieMap(_ cookieString: String) -> [String: String] {
        var map: [String: String] = [:]
        for part in cookieString.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            let val = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { map[key] = val }
        }
        return map
    }

    public static func hasAccountSession(_ cookieString: String) -> Bool {
        let map = parseCookieMap(cookieString)
        return (map["SAPISID"]?.isEmpty == false)
            || (map["__Secure-3PAPISID"]?.isEmpty == false)
            || (map["__Secure-1PAPISID"]?.isEmpty == false)
    }

    public static func authorizationHeader(cookieString: String, origin: String = InnerTubeClientProfile.musicOrigin) -> String? {
        let map = parseCookieMap(cookieString)
        let session = map["SAPISID"] ?? map["__Secure-3PAPISID"] ?? map["__Secure-1PAPISID"]
        guard let session, !session.isEmpty else { return nil }
        let epoch = Int(Date().timeIntervalSince1970)
        let input = "\(epoch) \(session) \(origin)"
        let digest = Insecure.SHA1.hash(data: Data(input.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "SAPISIDHASH \(epoch)_\(hex)"
    }
}

// MARK: - Stream Resolution Result

public struct ResolvedAudioStream: Sendable {
    public let videoId: String
    public let url: URL
    public let mimeType: String
    public let bitrate: Int
    public let contentLength: Int64?
    public let qualityLabel: String
    public let durationSeconds: Double?
    public let userAgent: String
    public let isHLS: Bool
    public let expiresAt: Date
    public let title: String?
    public let author: String?
    public let thumbnailURL: String?
}
