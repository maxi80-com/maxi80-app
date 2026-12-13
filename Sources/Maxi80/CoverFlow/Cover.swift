/// One album-artwork tile in the cover carousel. Covers are ordered oldest → newest;
/// the rightmost tile is the persistent "now" slot.
struct Cover: Identifiable, Equatable {
  let id: String
  /// Remote artwork URL (played songs). `nil` for the startup placeholder.
  var artworkURL: String? = nil
  /// Bundled asset name (startup placeholder). `nil` for played songs.
  var assetName: String? = nil
}

extension Cover {
  /// A generic cover for `imageName`: the URL of a downloaded seasonal cover, or the name of a bundled
  /// asset. The one place that tells the two apart for the carousel. A downloaded cover also carries a
  /// bundled asset name, which the image view shows if the download fails.
  static func generic(id: String, imageName: String) -> Cover {
    PlaceholderCover.isRemote(imageName)
      ? Cover(
        id: id, artworkURL: imageName,
        assetName: PlaceholderCover.fallbackName(forRemote: imageName))
      : Cover(id: id, assetName: imageName)
  }
}
