import Foundation
import Network
import CryptoKit

enum PadDeskNetwork {
    /// iPad 쪽 연결 큐. 유선 대기 연결을 세션에 그대로 넘기려고 한 큐를 같이 씀
    static let clientQueue = DispatchQueue(label: "paddesk.client.network", qos: .userInteractive)

    /// 순수 TCP (암호화·인증은 PadDeskAuth가 앱 수준에서 처리)
    static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true            // Nagle 끄기: 키 입력을 즉시 전송
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 4
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 8

        let params = NWParameters(tls: nil, tcp: tcp)
        params.includePeerToPeer = false        // AWDL은 지연 스파이크가 커서 끔
        params.serviceClass = .interactiveVideo // Wi-Fi WMM 우선순위(비디오 큐)
        params.allowLocalEndpointReuse = true
        return params
    }
}

/// 비밀번호 기반 챌린지-응답 인증 + 세션 키 유도.
/// 비밀번호 자체는 네트워크로 보내지 않는다.
enum PadDeskAuth {
    static func randomNonce() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        return Data(bytes)
    }

    private static func authKey(password: String) -> SymmetricKey {
        let secret = password.isEmpty ? "paddesk" : password
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(secret.utf8)),
                                      salt: Data("PadDesk-auth-salt-v2".utf8),
                                      info: Data("auth".utf8),
                                      outputByteCount: 32)
    }

    /// 클라이언트가 보내는 증명값
    static func proof(password: String, serverNonce: Data, clientNonce: Data) -> Data {
        let mac = HMAC<SHA256>.authenticationCode(for: serverNonce + clientNonce + Data("client".utf8),
                                                  using: authKey(password: password))
        return Data(mac)
    }

    static func verify(password: String, serverNonce: Data, clientNonce: Data, proof: Data) -> Bool {
        let expected = self.proof(password: password, serverNonce: serverNonce, clientNonce: clientNonce)
        guard expected.count == proof.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(expected, proof) { diff |= a ^ b }
        return diff == 0
    }

    /// (클라이언트→호스트 키, 호스트→클라이언트 키)
    static func sessionKeys(password: String, serverNonce: Data, clientNonce: Data) -> (c2s: SymmetricKey, s2c: SymmetricKey) {
        let base = authKey(password: password)
        let salt = serverNonce + clientNonce
        let c2s = HKDF<SHA256>.deriveKey(inputKeyMaterial: base, salt: salt, info: Data("c2s".utf8), outputByteCount: 32)
        let s2c = HKDF<SHA256>.deriveKey(inputKeyMaterial: base, salt: salt, info: Data("s2c".utf8), outputByteCount: 32)
        return (c2s, s2c)
    }
}
