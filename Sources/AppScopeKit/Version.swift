public enum AppScope {
    public static let version = "0.1.0"
    /// Defaults; a saved or MDM-managed setting can override them (see `Branding`).
    public static let defaultProductName = "AppScope"
    /// Owning organization, shown in help, version output, and exports.
    public static let defaultOrganization = "AES256Afro"
    /// Preferences domain for saved settings (and, later, MDM-managed ones).
    public static let preferencesDomain = "com.aes256.appscope"

    /// The product name in use: `Branding` setting `BrandProductName`, else the default.
    public static var productName: String { Branding.value(.productName) ?? defaultProductName }
    /// The owner line in use: `Branding` setting `BrandOrganization`, else the default.
    public static var organization: String { Branding.value(.organization) ?? defaultOrganization }
}
