import Foundation

/// Ways to support Arkiv's development, shown in Settings → General.
/// Each link opens in the default browser only when the user clicks it;
/// Arkiv itself makes no request. Keep in sync with `.github/FUNDING.yml`.
enum SupportLinks {
    struct Platform: Equatable {
        let name: String
        let detail: String
        let buttonTitle: String
        let url: URL
    }

    static let platforms: [Platform] = [
        Platform(name: "GitHub Sponsors", detail: "Monthly or one-time sponsorship through GitHub.",
                 buttonTitle: "Sponsor on GitHub…", url: URL(string: "https://github.com/sponsors/ish4ra")!),
        Platform(name: "Patreon", detail: "A monthly membership on Patreon.",
                 buttonTitle: "Join on Patreon…", url: URL(string: "https://www.patreon.com/c/ish4ra")!),
        Platform(name: "Ko-fi", detail: "A one-time tip or monthly support on Ko-fi.",
                 buttonTitle: "Support on Ko-fi…", url: URL(string: "https://ko-fi.com/ish4ra")!),
    ]

    static let footnote = "Arkiv is free and open source, and always will be. Donations are optional and unlock nothing; they help fund development, testing and new formats. Links open in your web browser."
}
