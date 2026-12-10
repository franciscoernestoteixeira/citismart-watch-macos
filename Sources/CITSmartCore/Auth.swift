import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Parâmetros do SSO Keycloak observados no tráfego do portal.
/// Nada aqui é inventado: issuer, clientID e redirectURI vieram da captura HAR.
public struct OIDCConfig: Codable, Sendable {
    /// Nome da instalação, definido por quem configura. O portal não expõe isso
    /// de forma confiável, então não é deduzido.
    public var installationName = "DATASUS"
    public var issuer = "https://sso-citsmartx.saude.gov.br/auth/realms/citsmartx"
    public var clientID = "front-manager"
    public var redirectURI = "https://demandasdatasus.saude.gov.br/portalservicos"
    public var scope = "openid"
    public var portalBaseURL = "https://demandasdatasus.saude.gov.br"
    /// Tela "Minhas Solicitações" do Centro de Experiência, conforme o portal.
    public var myRequestsURL = "https://demandasdatasus.saude.gov.br/portalservicos/pages/experienceCenter/experienceCenter.load?iframe=false&language=en-US#/ec?idExperienceCenter=8&activeSectionItemUuid=7e71973d-4f8aea40-19e0bbf3-e9c7f725"
    public init() {}
    /// Trocar qualquer um destes invalida a sessão: é outro servidor ou outro cliente.
    public func sameServer(as other: OIDCConfig) -> Bool {
        issuer == other.issuer && clientID == other.clientID
            && redirectURI == other.redirectURI && portalBaseURL == other.portalBaseURL
    }
    /// Decodificação tolerante: campo novo não invalida a configuração salva.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let padrao = OIDCConfig()
        installationName = try c.decodeIfPresent(String.self, forKey: .installationName) ?? padrao.installationName
        issuer = try c.decodeIfPresent(String.self, forKey: .issuer) ?? padrao.issuer
        clientID = try c.decodeIfPresent(String.self, forKey: .clientID) ?? padrao.clientID
        redirectURI = try c.decodeIfPresent(String.self, forKey: .redirectURI) ?? padrao.redirectURI
        scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? padrao.scope
        portalBaseURL = try c.decodeIfPresent(String.self, forKey: .portalBaseURL) ?? padrao.portalBaseURL
        myRequestsURL = try c.decodeIfPresent(String.self, forKey: .myRequestsURL) ?? padrao.myRequestsURL
    }
    public var authorizationEndpoint: String { issuer + "/protocol/openid-connect/auth" }
    public var tokenEndpoint: String { issuer + "/protocol/openid-connect/token" }
}

public struct TokenSet: Codable, Sendable {
    public var accessToken: String
    public var refreshToken: String
    public var obtainedAt: Date
    public var expiresIn: Int
    public var refreshExpiresIn: Int
    public init(accessToken: String, refreshToken: String, obtainedAt: Date = Date(), expiresIn: Int, refreshExpiresIn: Int) {
        self.accessToken = accessToken; self.refreshToken = refreshToken
        self.obtainedAt = obtainedAt; self.expiresIn = expiresIn; self.refreshExpiresIn = refreshExpiresIn
    }
    /// Margem de 60s para não usar um token que expira durante a requisição.
    public var accessValid: Bool { Date() < obtainedAt.addingTimeInterval(TimeInterval(max(0, expiresIn - 60))) }
    public var refreshValid: Bool { Date() < obtainedAt.addingTimeInterval(TimeInterval(max(0, refreshExpiresIn - 30))) }
}

public struct SessionUser: Sendable {
    public let id: Int
    public let login: String
    public let name: String
    public init(id: Int, login: String, name: String) { self.id = id; self.login = login; self.name = name }
}

public enum PKCE {
    public static func verifier() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: UInt8.min...UInt8.max, using: &generator) }
        return base64URL(Data(bytes))
    }
    /// S256, como o portal usa. Sem CryptoKit não há como derivar o desafio.
    public static func challenge(for verifier: String) -> String? {
        #if canImport(CryptoKit)
        return base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        #else
        return nil
        #endif
    }
    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public struct AuthRequest: Sendable {
    public let url: URL
    public let verifier: String
    public let state: String
    public let redirectURI: String
}

public actor AuthClient {
    let config: OIDCConfig
    public init(config: OIDCConfig = OIDCConfig()) { self.config = config }

    /// Com `silent`, acrescenta prompt=none: o SSO não desenha nada, ou devolve
    /// o código porque a sessão dele ainda está viva, ou devolve erro. Serve
    /// para reconectar sem incomodar quem acabou de ligar a máquina.
    public func authorizationRequest(silent: Bool = false) throws -> AuthRequest {
        let verifier = PKCE.verifier()
        guard let challenge = PKCE.challenge(for: verifier) else { throw MonitorError.malformed }
        let state = UUID().uuidString
        guard var components = URLComponents(string: config.authorizationEndpoint) else { throw MonitorError.malformed }
        components.queryItems = [
            .init(name: "client_id", value: config.clientID),
            .init(name: "redirect_uri", value: config.redirectURI),
            .init(name: "state", value: state),
            .init(name: "response_mode", value: "fragment"),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: config.scope),
            .init(name: "nonce", value: UUID().uuidString),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256")
        ]
        if silent { components.queryItems?.append(.init(name: "prompt", value: "none")) }
        guard let url = components.url else { throw MonitorError.malformed }
        return AuthRequest(url: url, verifier: verifier, state: state, redirectURI: config.redirectURI)
    }

    public func exchange(code: String, verifier: String) async throws -> TokenSet {
        try await token(form: [
            "grant_type": "authorization_code",
            "code": code,
            "client_id": config.clientID,
            "redirect_uri": config.redirectURI,
            "code_verifier": verifier
        ])
    }

    public func refresh(_ refreshToken: String) async throws -> TokenSet {
        try await token(form: [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": config.clientID
        ])
    }

    private func token(form: [String: String]) async throws -> TokenSet {
        guard let url = URL(string: config.tokenEndpoint), url.scheme == "https" else { throw MonitorError.malformed }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(encode(form).utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let code = (response as? HTTPURLResponse)?.statusCode else { throw MonitorError.malformed }
        if code == 400 || code == 401 { throw MonitorError.unauthorized }
        guard (200..<300).contains(code) else { throw MonitorError.status(code) }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String,
              let refresh = json["refresh_token"] as? String else { throw MonitorError.malformed }
        return TokenSet(
            accessToken: access,
            refreshToken: refresh,
            expiresIn: (json["expires_in"] as? NSNumber)?.intValue ?? 300,
            refreshExpiresIn: (json["refresh_expires_in"] as? NSNumber)?.intValue ?? 1800
        )
    }

    /// Troca o access_token por sessão de cookie no portal, como o front-manager faz.
    public func openSession(accessToken: String) async throws {
        guard let url = URL(string: config.portalBaseURL + "/_api/set-cookie"), url.scheme == "https" else { throw MonitorError.malformed }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(config.portalBaseURL, forHTTPHeaderField: "Origin")
        request.httpBody = Data(encode(["HYPER-AUTH-TOKEN": accessToken]).utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let code = (response as? HTTPURLResponse)?.statusCode else { throw MonitorError.malformed }
        if code == 401 || code == 403 { throw MonitorError.unauthorized }
        guard (200..<300).contains(code) else { throw MonitorError.status(code) }
    }

    /// Confirma se a sessão de cookie está de pé e devolve quem está logado.
    public func userLogged() async throws -> SessionUser {
        guard let url = URL(string: config.portalBaseURL + "/citsmart/rest/citajax/experienceCenter/getUserLogged"), url.scheme == "https" else { throw MonitorError.malformed }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(config.portalBaseURL, forHTTPHeaderField: "Origin")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["realUrl": "/citsmart/experienceCenter/experienceCenter.load"])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let code = (response as? HTTPURLResponse)?.statusCode else { throw MonitorError.malformed }
        if code == 401 || code == 403 { throw MonitorError.unauthorized }
        guard (200..<300).contains(code) else { throw MonitorError.status(code) }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let login = json["login"] as? String,
              let id = (json["idUsuario"] as? NSNumber)?.intValue else { throw MonitorError.unauthorized }
        let name = (json["nomeUsuario"] as? String) ?? login
        return SessionUser(id: id, login: login, name: name.trimmingCharacters(in: CharacterSet(charactersIn: " -")))
    }

    private func encode(_ form: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return form.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }
}
