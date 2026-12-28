// SPDX-License-Identifier: MPL-2.0
import CFNetwork
import Foundation

// Ask macOS for the route of each destination, including proxy exceptions.
// Never inherit a shell's proxy credentials, Node options or certificate paths.
enum OpenAINetwork {
    static let auth = "auth.openai.com"

    static func routes() -> [String: String] {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() else { return [:] }
        return routes(settings)
    }

    static func routes(_ settings: CFDictionary) -> [String: String] {
        var result: [String: String] = [:]
        for host in [auth, "chatgpt.com", "api.openai.com"] {
            let url = URL(string: "https://" + host)!
            let options = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue()
            guard let proxy = (options as? [[String: Any]])?.first,
                  let type = proxy[kCFProxyTypeKey as String] as? String,
                  type == kCFProxyTypeHTTPS as String || type == kCFProxyTypeHTTP as String,
                  let name = proxy[kCFProxyHostNameKey as String] as? String,
                  name.range(of: #"^[a-zA-Z0-9.:-]+\z"#, options: .regularExpression) != nil,
                  let port = proxy[kCFProxyPortNumberKey as String] as? Int, (1...65535).contains(port)
            else { continue }
            // The macOS Secure Web Proxy uses HTTP CONNECT to the HTTPS target.
            let authority = name.contains(":") ? "[\(name)]" : name
            result[host] = "http://\(authority):\(port)"
        }
        return result
    }
}
