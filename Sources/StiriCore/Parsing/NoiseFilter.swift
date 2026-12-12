import Foundation

/// Flags advertorials, horoscopes and promotional pieces.
public enum NoiseFilter {
    public static func isNoise(title: String, rawCategory: String?, url: URL) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("(P)") || trimmed.hasPrefix("P:") || trimmed.hasPrefix("(Advertorial)") {
            return true
        }
        let normalizedTitle = RomanianText.normalize(trimmed)
        let category = RomanianText.normalize(rawCategory ?? "")
        let path = url.path().lowercased()

        let noiseWords = ["horoscop", "advertorial", "zodia ", "zodiile", "cod promotional", "reducere de", "promotie"]
        if noiseWords.contains(where: normalizedTitle.contains) { return true }
        // Agerpres "Comunicat de presă" items are paid press releases.
        if normalizedTitle.hasPrefix("comunicat de presa") || path.contains("/comunicate") { return true }
        if category.contains("advertorial") || category.contains("horoscop") || category.contains("promo") {
            return true
        }
        if path.contains("advertorial") || path.contains("horoscop") || path.contains("/promo") {
            return true
        }
        return false
    }
}
