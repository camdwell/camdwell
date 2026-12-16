import Foundation

/// Reject user info, extra URL components and path injection before a recording
/// request can leave the recorder's network. The caller also checks the saved pair.
public enum PlaybackFallback {
    public static func validEndpoint(_ base: String, cameraID: String) -> Bool {
        guard let url = URLComponents(string: base),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty, !cameraID.isEmpty, cameraID != ".", cameraID != ".."
        else { return false }
        return cameraID.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                || $0 == 45 || $0 == 95 || $0 == 46
        }
    }
}

