import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/providers/download_queue_provider.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/library_counts_provider.dart';
import 'package:mornye/providers/library_mixes_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/providers/wishlist_owned_provider.dart';
import 'package:mornye/services/album_completeness.dart';

/// The rows of Home's "Finish your collection", in their order.
enum HomeUnfinishedRow { wishlist, incompleteAlbums, failedDownloads }

/// Loose ends of the collection, as counts.
@immutable
class HomeUnfinished {
  const HomeUnfinished({
    this.wishlist = 0,
    this.incompleteAlbums = 0,
    this.failedDownloads = 0,
  });

  /// Wishlist songs with no Library entry.
  final int wishlist;
  final int incompleteAlbums;
  final int failedDownloads;

  int countOf(HomeUnfinishedRow row) => switch (row) {
    HomeUnfinishedRow.wishlist => wishlist,
    HomeUnfinishedRow.incompleteAlbums => incompleteAlbums,
    HomeUnfinishedRow.failedDownloads => failedDownloads,
  };

  /// The rows with something to show.
  List<HomeUnfinishedRow> get rows => [
    for (final row in HomeUnfinishedRow.values)
      if (countOf(row) > 0) row,
  ];

  bool get isEmpty => rows.isEmpty;

  @override
  bool operator ==(Object other) =>
      other is HomeUnfinished &&
      wishlist == other.wishlist &&
      incompleteAlbums == other.incompleteAlbums &&
      failedDownloads == other.failedDownloads;

  @override
  int get hashCode => Object.hash(wishlist, incompleteAlbums, failedDownloads);
}

/// The Library count under its Incomplete albums filter, shared with the
/// Library tab when that filter is on.
LibraryCountsRequest incompleteAlbumsCountRequest({
  required bool localLibraryEnabled,
}) => LibraryCountsRequest(
  searchQuery: '',
  filterSource: null,
  filterQuality: null,
  filterFormat: null,
  filterMetadata: incompleteAlbumFilter,
  localLibraryEnabled: localLibraryEnabled,
);

/// Assessing every album waits, as the mixes do, until startup settles.
final homeIncompleteAlbumCountProvider = FutureProvider.autoDispose<int>((
  ref,
) async {
  if (!ref.watch(libraryMixesStartupProvider)) return 0;
  final includeLocal = ref.watch(
    settingsProvider.select((s) => s.localLibraryEnabled),
  );
  final counts = await ref.watch(
    libraryCountsProvider(
      incompleteAlbumsCountRequest(localLibraryEnabled: includeLocal),
    ).future,
  );
  return counts.albumCount;
});

/// Wishlist songs that are not in the Library yet. It asks the Library after
/// startup.
final homeWishlistMissingProvider = Provider.autoDispose<int>((ref) {
  final wishlist = ref.watch(
    libraryCollectionsProvider.select((s) => s.wishlist),
  );
  if (wishlist.isEmpty || !ref.watch(libraryMixesStartupProvider)) return 0;
  final owned = ref.watch(wishlistOwnedKeysProvider);
  // A lookup that fails leaves the Wishlist's own count.
  final keys = owned.hasError ? const <String>{} : owned.value;
  if (keys == null) return 0;
  return wishlist.where((entry) => !keys.contains(entry.key)).length;
});

/// Every row's count. A count still loading reads as nothing, so its row
/// appears once known instead of showing a placeholder.
final homeUnfinishedProvider = Provider.autoDispose<HomeUnfinished>(
  (ref) => HomeUnfinished(
    wishlist: ref.watch(homeWishlistMissingProvider),
    incompleteAlbums: ref.watch(
      homeIncompleteAlbumCountProvider.select((s) => s.value ?? 0),
    ),
    failedDownloads: ref.watch(
      downloadQueueProvider.select((s) => s.failedCount),
    ),
  ),
);
