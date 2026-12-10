import Foundation

enum BackendConfig {
    static let baseURL = URL(string: "https://svenska-api.dima-ib.xyz:8443")!

    /// Google Auth Platform iOS client for bundle `dima.SWE-Dialogs` (not a secret).
    /// Empty hides "Logga in med Google"; the backend must list the same id
    /// (`JAHA_GOOGLE_IOS_CLIENT_ID` / `GOOGLE_IOS_CLIENT_ID`).
    static let googleIOSClientID = ""
}
