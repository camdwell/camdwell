import Foundation

/// Authenticated Camdwell requests must not forward credentials to another origin or downgrade HTTPS.
public enum ServerRedirectPolicy {
    public static func allows(from source: URL?, to destination: URL?) -> Bool {
        guard let source, let destination,
              let sourceScheme = source.scheme?.lowercased(),
              let destinationScheme = destination.scheme?.lowercased(),
              sourceScheme == destinationScheme,
              ["http", "https"].contains(sourceScheme),
              let sourceHost = source.host?.lowercased(),
              let destinationHost = destination.host?.lowercased(),
              sourceHost == destinationHost,
              (source.port ?? defaultPort(sourceScheme)) == (destination.port ?? defaultPort(destinationScheme)),
              destination.user == nil, destination.password == nil else { return false }
        return true
    }

    private static func defaultPort(_ scheme: String) -> Int { scheme == "https" ? 443 : 80 }
}
