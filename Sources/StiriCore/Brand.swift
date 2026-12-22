/// The app's public name, in one place: interface texts, exports and (through
/// scripts/package.sh, which reads this line) the bundle all use it.
///
/// It never appears in the bundle id, the data folder or `NewsRO-Sync.json`: those stay put,
/// so a new name keeps everybody's settings, saved articles and sync folder.
public enum Brand {
    public static let name = "NewsRO"
}
