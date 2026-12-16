import Foundation

/// Authenticated Camdwell requests must not forward credentials to another origin or downgrade HTTPS.
public enum ServerRedirectPolicy {
    public static func allows(from source: URL?, to destination: URL?) -> Bool {
        guard let source, let destination,
              let sourceScheme = source.scheme?.lowercased(),
              let destinationScheme = destination.scheme?.lowercased(),
              ["http", "https"].contains(sourceScheme), ["http", "https"].contains(destinationScheme),
              let sourceHost = source.host?.lowercased(),
              let destinationHost = destination.host?.lowercased(),
              sourceHost == destinationHost,
              destination.user == nil, destination.password == nil else { return false }
        let sourcePort = source.port ?? defaultPort(sourceScheme), destinationPort = destination.port ?? defaultPort(destinationScheme)
        if sourceScheme == destinationScheme { return sourcePort == destinationPort }
        // The one change of scheme allowed: the same host moving a plain request to HTTPS on the usual ports
        // (a proxy in front of the server does this). HTTPS is never left for plain HTTP.
        return sourceScheme == "http" && destinationScheme == "https" && sourcePort == 80 && destinationPort == 443
    }

    private static func defaultPort(_ scheme: String) -> Int { scheme == "https" ? 443 : 80 }
}
