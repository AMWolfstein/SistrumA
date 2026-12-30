import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/album_track_time.dart';
import 'package:mornye/models/download_item.dart' show DownloadStatus;
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/download_queue_provider.dart'
    show downloadQueueLookupProvider;
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/link/link_protocol.dart';
import 'package:mornye/services/suggestion_outcomes.dart' show SuggestionAction;
import 'package:mornye/controllers/clickable_metadata.dart';
import 'package:mornye/controllers/local_playback.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:mornye/utils/service_track_link.dart';
import 'package:mornye/widgets/desktop/context_menu.dart';
import 'package:mornye/widgets/link/link_actions.dart';
import 'package:mornye/widgets/playlist_picker_sheet.dart';
import 'package:mornye/widgets/mornye_context_menu.dart';
import 'package:mornye/widgets/song_menu/song_menu_sheet.dart';
import 'package:mornye/widgets/song_share_sheet.dart';
import 'package:mornye/widgets/app_icon.dart';
import 'package:mornye/widgets/app_icon_button.dart';
import 'package:mornye/widgets/app_snack_bar.dart';
import 'package:mornye/widgets/player_artwork.dart';
import 'package:mornye/widgets/settings_group.dart';
import 'package:mornye/widgets/track_collection_action_policy.dart';
import 'package:mornye/widgets/track_detail_actions.dart';

export 'package:mornye/widgets/song_action_sheet.dart'
    show SongActionSheet, SongSheetHeader;

class TrackCollectionQuickActions extends ConsumerWidget {
  final Track track;
  final bool hasLocalPlaybackCandidate;

  /// A 32dp pointer target for desktop table rows.
  final bool dense;

  const TrackCollectionQuickActions({
    super.key,
    required this.track,
    this.hasLocalPlaybackCandidate = false,
    this.dense = false,
  });

  /// Track options at [position] or on [context]: the song's menu
  /// ([showSongMenu]) in Material, in Mornye a popover on phones and tablets
  /// and a context menu on a computer. [onAction] hears the options that
  /// show interest in the song. [held] is for a long press: Mornye then
  /// shows the song over its menu. [onSaveCover] adds Save Cover Art on a
  /// computer, for rows whose cover saves on a long press elsewhere.
  static void showTrackOptionsSheet(
    BuildContext context,
    WidgetRef ref,
    Track track, {
    bool hasLocalPlaybackCandidate = false,
    Offset? position,
    bool held = false,
    ValueChanged<SuggestionAction>? onAction,
    VoidCallback? onSaveCover,
  }) {
    final origin =
        position ??
        contextMenuOriginOf(context) ??
        MediaQuery.sizeOf(context).center(Offset.zero);
    List<List<ContextMenuAction>> groups(
      BuildContext context, [
      WidgetRef? live,
    ]) => [
      ...trackOptionMenuGroups(
        context,
        ref,
        track,
        hasLocalPlaybackCandidate: hasLocalPlaybackCandidate,
        onAction: onAction,
        live: live,
      ),
      if (onSaveCover != null && isDesktopPlatform)
        [
          ContextMenuAction(
            icon: Icons.image_outlined,
            label: context.l10n.trackSaveCoverArt,
            kind: MenuKind.saveCover,
            onSelected: onSaveCover,
          ),
        ],
    ];
    if (materialRefreshedLayout(context)) {
      showSongMenu(
        context,
        at: origin,
        menu: (menu, menuRef) => SongMenu(
          subject: MenuSubject(
            title: track.name,
            subtitle: track.artistName,
            note: AlbumTrackTime.compact.label(track.duration),
            art: track.coverUrl,
            explicit: track.explicit == true,
          ),
          groups: groups(menu, menuRef),
        ),
      );
      return;
    }
    if (isDesktopPlatform) {
      showContextMenu(context, position: origin, groups: groups(context));
      return;
    }
    showMornyeContextMenu<void>(
      context: context,
      preview: held
          ? MornyeMenuPreview(
              cover: PlayerArtwork(
                artUri: track.coverUrl,
                colorScheme: Theme.of(context).colorScheme,
                cacheWidth:
                    (MornyeMenuPreview.coverSize *
                            MediaQuery.devicePixelRatioOf(context))
                        .round(),
                iconSize: 32,
              ),
              title: track.name,
              subtitle: track.artistName,
              caption: track.albumName,
            )
          : null,
      builder: (_) => _TrackOptionsSheet(
        track: track,
        hasLocalPlaybackCandidate: hasLocalPlaybackCandidate,
        onAction: onAction,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = Theme.of(context).colorScheme;

    return AppIconButton(
      tooltip: MaterialLocalizations.of(context).showMenuTooltip,
      icon: AppIcon(
        context.isMornye ? CupertinoIcons.ellipsis : Icons.more_vert,
        color: colorScheme.onSurfaceVariant,
        size: 20,
      ),
      onPressed: () => showTrackOptionsSheet(
        context,
        ref,
        track,
        hasLocalPlaybackCandidate: hasLocalPlaybackCandidate,
        position: contextMenuPositionBelow(context),
      ),
      padding: EdgeInsets.zero,
      constraints: dense
          ? const BoxConstraints(minWidth: 32, minHeight: 32)
          : const BoxConstraints(minWidth: 48, minHeight: 48),
      style: dense
          ? IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            )
          : null,
    );
  }
}

/// The text "Copy track and artist" puts on the clipboard.
String trackAndArtistText(Track track) => '${track.name} - ${track.artistName}';

/// Copies [text] and confirms it on [context]'s messenger.
void copyTrackText(BuildContext context, String text) {
  Clipboard.setData(ClipboardData(text: text));
  if (!context.mounted) return;
  showAppSnackBar(context, content: Text(context.l10n.trackCopiedToClipboard));
}

/// The track options as menu groups: playback and download, collections,
/// navigation, then copying. [onAction] hears the options that show interest
/// in the song. [live] is the ref of an open song menu, which shows what it
/// changes in place and has some more options.
List<List<ContextMenuAction>> trackOptionMenuGroups(
  BuildContext context,
  WidgetRef ref,
  Track track, {
  bool hasLocalPlaybackCandidate = false,
  ValueChanged<SuggestionAction>? onAction,
  WidgetRef? live,
}) {
  final l10n = context.l10n;
  final root = Navigator.of(context, rootNavigator: true).context;
  final phone = live != null;
  T look<T>(ProviderListenable<T> provider) =>
      live == null ? ref.read(provider) : live.watch(provider);
  final collections = look(libraryCollectionsProvider);
  final isLoved = collections.isLoved(track);
  final isInWishlist = collections.isInWishlist(track);
  final settings = look(settingsProvider);
  final extensions = look(extensionProvider);
  final download = phone
      ? look(downloadQueueLookupProvider.select((l) => l.byTrackId[track.id]))
      : null;
  final downloaded = download?.status == DownloadStatus.completed;
  final qualityVariantAction = resolveQualityVariantMenuAction(
    allowQualityVariants: settings.allowQualityVariants,
    hasLocalPlaybackCandidate: hasLocalPlaybackCandidate || downloaded,
  );
  final link = serviceTrackLinkFor(track, extensions: extensions.extensions);
  final linkClient = phone ? look(linkPhoneClientProvider) : null;
  // A failed one can be started again, as can one whose file is gone.
  final underWay = switch (download?.status) {
    DownloadStatus.queued ||
    DownloadStatus.downloading ||
    DownloadStatus.finalizing => download!.progress.clamp(0.0, 1.0),
    _ => null,
  };
  // Without a question first, the menu stays and shows the download.
  final downloadStays =
      phone &&
      !settings.askQualityBeforeDownload &&
      resolveEffectiveDownloadService(
        settings.defaultService,
        extensions,
      ).isNotEmpty;
  final artist = track.artistName.trim();
  final album = track.albumName.trim();

  void notify(String message) {
    if (!root.mounted) return;
    showAppSnackBar(root, content: Text(message));
  }

  Future<void> toggle({required bool wishlist}) async {
    if (!(wishlist ? isInWishlist : isLoved)) {
      onAction?.call(
        wishlist ? SuggestionAction.wishlisted : SuggestionAction.loved,
      );
    }
    final notifier = ref.read(libraryCollectionsProvider.notifier);
    final added = wishlist
        ? await notifier.toggleWishlist(track)
        : await notifier.toggleLoved(track);
    if (phone || !root.mounted) return;
    final l10n = root.l10n;
    notify(
      wishlist
          ? (added
                ? l10n.collectionAddedToWishlist(track.name)
                : l10n.collectionRemovedFromWishlist(track.name))
          : (added
                ? l10n.collectionAddedToLoved(track.name)
                : l10n.collectionRemovedFromLoved(track.name)),
    );
  }

  void copy(String text) => copyTrackText(root, text);

  return [
    [
      if (qualityVariantAction == QualityVariantMenuAction.playLocal)
        ContextMenuAction(
          icon: Icons.play_arrow_rounded,
          label: l10n.trackMetadataPlay,
          kind: MenuKind.play,
          onSelected: () async {
            final played = await playLocalIfAvailable(root, ref, track);
            if (!played && root.mounted) {
              notify(root.l10n.snackbarFileNotFound);
            }
          },
        ),
      ContextMenuAction(
        icon: downloaded ? Icons.check_rounded : Icons.download_outlined,
        label: l10n.dialogDownload,
        kind: MenuKind.download,
        short: downloaded
            ? l10n.trackDownloaded
            : underWay == null
            ? null
            : '${(underWay * 100).round()}%',
        progress: underWay,
        stays: downloadStays,
        hosted: !downloadStays,
        onSelected: underWay != null
            ? null
            : () async {
                onAction?.call(SuggestionAction.downloaded);
                await downloadSingleTrack(
                  root,
                  ref,
                  track,
                  announce: !downloadStays,
                );
              },
      ),
      if (qualityVariantAction ==
          QualityVariantMenuAction.downloadAnotherQuality)
        ContextMenuAction(
          icon: Icons.high_quality_outlined,
          label: l10n.trackOptionDownloadQualityVariant,
          hosted: true,
          onSelected: () async {
            onAction?.call(SuggestionAction.downloaded);
            await downloadSingleTrack(
              root,
              ref,
              track,
              forceQualityPicker: true,
            );
          },
        ),
      // A phone host downloads nothing for other phones.
      if (linkClient != null &&
          linkClient.server.supports(LinkHostFeatures.downloads))
        ContextMenuAction(
          icon: Icons.computer,
          label: l10n.linkDownloadOnDesktop(linkDesktopName(linkClient)),
          onSelected: () {
            onAction?.call(SuggestionAction.downloaded);
            linkDownloadTracksOnDesktop(root, ref, [track]);
          },
        ),
    ],
    [
      ContextMenuAction(
        icon: isLoved ? Icons.favorite : Icons.favorite_border,
        label: isLoved
            ? l10n.trackOptionRemoveFromLoved
            : l10n.trackOptionAddToLoved,
        kind: MenuKind.love,
        checked: phone && isLoved,
        stays: true,
        onSelected: () => toggle(wishlist: false),
      ),
      ContextMenuAction(
        icon: isInWishlist
            ? Icons.playlist_add_check_circle
            : Icons.add_circle_outline,
        label: isInWishlist
            ? l10n.trackOptionRemoveFromWishlist
            : l10n.trackOptionAddToWishlist,
        kind: MenuKind.wishlist,
        checked: phone && isInWishlist,
        stays: true,
        onSelected: () => toggle(wishlist: true),
      ),
      ContextMenuAction(
        icon: Icons.playlist_add,
        label: l10n.collectionAddToPlaylist,
        kind: MenuKind.addToPlaylist,
        onSelected: () async {
          onAction?.call(SuggestionAction.playlisted);
          await showAddTrackToPlaylistSheet(root, ref, track);
        },
      ),
    ],
    [
      ContextMenuAction(
        icon: Icons.album_outlined,
        label: l10n.homeGoToAlbum,
        kind: MenuKind.album,
        short: album.isEmpty ? null : album,
        value: album.isEmpty ? null : l10n.trackAlbum,
        art: track.coverUrl,
        onSelected: () {
          onAction?.call(SuggestionAction.opened);
          navigateToTrackAlbum(root, track);
        },
      ),
      if (phone && artist.isNotEmpty)
        ContextMenuAction(
          icon: Icons.person_outline_rounded,
          label: l10n.mornyeGoToArtist,
          kind: MenuKind.artist,
          short: artist,
          value: l10n.trackArtist,
          onSelected: () {
            onAction?.call(SuggestionAction.opened);
            navigateToArtistCredits(
              root,
              artistNames: track.artistName,
              artistIds: track.artistId,
              extensionId: track.source,
            );
          },
        ),
    ],
    [
      if (phone)
        ContextMenuAction(
          icon: Icons.ios_share,
          label: l10n.trackMetadataShare,
          kind: MenuKind.share,
          hosted: true,
          onSelected: () =>
              showSongShare(root, title: track.name, artist: track.artistName),
        ),
      ContextMenuAction(
        icon: Icons.content_copy_rounded,
        label: l10n.trackOptionCopyTrackName,
        kind: MenuKind.copy,
        onSelected: () => copy(track.name),
      ),
      ContextMenuAction(
        icon: Icons.person_outline_rounded,
        label: l10n.trackOptionCopyArtist,
        kind: MenuKind.copy,
        onSelected: () => copy(track.artistName),
      ),
      if (phone && album.isNotEmpty)
        ContextMenuAction(
          icon: Icons.album_outlined,
          label: l10n.trackOptionCopyAlbum,
          kind: MenuKind.copy,
          onSelected: () => copy(album),
        ),
      ContextMenuAction(
        icon: Icons.copy_all_rounded,
        label: l10n.trackOptionCopyTrackAndArtist,
        kind: MenuKind.copy,
        onSelected: () => copy(trackAndArtistText(track)),
      ),
      if (link != null)
        ContextMenuAction(
          icon: Icons.link,
          label: l10n.shareSheetCopyLink,
          kind: MenuKind.copy,
          onSelected: () {
            Clipboard.setData(ClipboardData(text: link.webUrl));
            if (root.mounted) {
              notify(root.l10n.trackCopiedToClipboard);
            }
          },
        ),
    ],
  ];
}

class _TrackOptionsSheet extends ConsumerWidget {
  final Track track;
  final bool hasLocalPlaybackCandidate;

  final ValueChanged<SuggestionAction>? onAction;

  const _TrackOptionsSheet({
    required this.track,
    required this.hasLocalPlaybackCandidate,
    this.onAction,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final link = serviceTrackLinkFor(
      track,
      extensions: ref.watch(extensionProvider.select((s) => s.extensions)),
    );

    final isLoved = ref.watch(
      libraryCollectionsProvider.select((state) => state.isLoved(track)),
    );
    final isInWishlist = ref.watch(
      libraryCollectionsProvider.select((state) => state.isInWishlist(track)),
    );
    final allowQualityVariants = ref.watch(
      settingsProvider.select((settings) => settings.allowQualityVariants),
    );
    final qualityVariantAction = resolveQualityVariantMenuAction(
      allowQualityVariants: allowQualityVariants,
      hasLocalPlaybackCandidate: hasLocalPlaybackCandidate,
    );
    final pairedClient = ref.watch(linkPhoneClientProvider);
    // A phone host downloads nothing for other phones.
    final linkClient =
        pairedClient != null &&
            pairedClient.server.supports(LinkHostFeatures.downloads)
        ? pairedClient
        : null;

    final l10n = context.l10n;
    return MornyeContextMenu(
      quickActions: [
        MornyeMenuAction(
          icon: CupertinoIcons.arrow_down_circle_fill,
          label: l10n.dialogDownload,
          onPressed: () {
            final root = Navigator.of(context, rootNavigator: true).context;
            Navigator.pop(context);
            onAction?.call(SuggestionAction.downloaded);
            downloadSingleTrack(root, ref, track);
          },
        ),
        MornyeMenuAction(
          icon: CupertinoIcons.star_fill,
          label: isLoved ? l10n.mornyeFavorited : l10n.mornyeFavorite,
          selected: isLoved,
          onPressed: () => _toggleCollection(context, ref, wishlist: false),
        ),
        MornyeMenuAction(
          icon: CupertinoIcons.share_solid,
          label: l10n.trackMetadataShare,
          onPressed: () {
            final root = Navigator.of(context, rootNavigator: true).context;
            Navigator.pop(context);
            showSongShare(root, title: track.name, artist: track.artistName);
          },
        ),
      ],
      groups: [
        [
          if (qualityVariantAction == QualityVariantMenuAction.playLocal)
            MornyeMenuAction(
              icon: CupertinoIcons.play,
              label: l10n.trackMetadataPlay,
              onPressed: () => _playLocal(context, ref),
            ),
          if (qualityVariantAction ==
              QualityVariantMenuAction.downloadAnotherQuality)
            MornyeMenuAction(
              icon: CupertinoIcons.arrow_down_circle,
              label: l10n.trackOptionDownloadQualityVariant,
              onPressed: () => _downloadQualityVariant(context, ref),
            ),
          if (linkClient != null)
            MornyeMenuAction(
              icon: CupertinoIcons.desktopcomputer,
              label: l10n.linkDownloadOnDesktop(linkDesktopName(linkClient)),
              onPressed: () => _downloadOnDesktop(context, ref),
            ),
          MornyeMenuAction(
            icon: CupertinoIcons.square_stack,
            label: l10n.homeGoToAlbum,
            onPressed: () => _goToAlbum(context),
          ),
        ],
        [
          MornyeMenuAction(
            icon: CupertinoIcons.text_badge_plus,
            label: l10n.collectionAddToPlaylist,
            onPressed: () {
              final root = Navigator.of(context, rootNavigator: true).context;
              Navigator.pop(context);
              onAction?.call(SuggestionAction.playlisted);
              showAddTrackToPlaylistSheet(root, ref, track);
            },
          ),
          MornyeMenuAction(
            icon: isInWishlist
                ? CupertinoIcons.checkmark_circle
                : CupertinoIcons.add_circled,
            label: isInWishlist
                ? l10n.trackOptionRemoveFromWishlist
                : l10n.trackOptionAddToWishlist,
            onPressed: () => _toggleCollection(context, ref, wishlist: true),
          ),
        ],
        [
          MornyeMenuAction(
            icon: CupertinoIcons.doc_on_doc,
            label: l10n.trackOptionCopyTrackName,
            onPressed: () => _copyText(context, track.name),
          ),
          MornyeMenuAction(
            icon: CupertinoIcons.person,
            label: l10n.trackOptionCopyArtist,
            onPressed: () => _copyText(context, track.artistName),
          ),
          MornyeMenuAction(
            icon: CupertinoIcons.doc_on_doc,
            label: l10n.trackOptionCopyTrackAndArtist,
            onPressed: () => _copyText(context, trackAndArtistText(track)),
          ),
          if (link != null)
            MornyeMenuAction(
              icon: CupertinoIcons.link,
              label: l10n.shareSheetCopyLink,
              onPressed: () => _copyLink(context, link),
            ),
        ],
      ],
    );
  }

  void _downloadQualityVariant(BuildContext context, WidgetRef ref) {
    final rootContext = Navigator.of(context, rootNavigator: true).context;
    Navigator.pop(context);
    onAction?.call(SuggestionAction.downloaded);
    downloadSingleTrack(rootContext, ref, track, forceQualityPicker: true);
  }

  void _downloadOnDesktop(BuildContext context, WidgetRef ref) {
    final rootContext = Navigator.of(context, rootNavigator: true).context;
    Navigator.pop(context);
    onAction?.call(SuggestionAction.downloaded);
    linkDownloadTracksOnDesktop(rootContext, ref, [track]);
  }

  Future<void> _toggleCollection(
    BuildContext context,
    WidgetRef ref, {
    required bool wishlist,
  }) async {
    // The menu is gone before a slow save ends; the message needs the root.
    final root = Navigator.of(context, rootNavigator: true).context;
    final notifier = ref.read(libraryCollectionsProvider.notifier);
    final collections = ref.read(libraryCollectionsProvider);
    Navigator.pop(context);
    if (!(wishlist
        ? collections.isInWishlist(track)
        : collections.isLoved(track))) {
      onAction?.call(
        wishlist ? SuggestionAction.wishlisted : SuggestionAction.loved,
      );
    }
    final added = wishlist
        ? await notifier.toggleWishlist(track)
        : await notifier.toggleLoved(track);
    if (!root.mounted) return;
    final l10n = root.l10n;
    final message = wishlist
        ? (added
              ? l10n.collectionAddedToWishlist(track.name)
              : l10n.collectionRemovedFromWishlist(track.name))
        : (added
              ? l10n.collectionAddedToLoved(track.name)
              : l10n.collectionRemovedFromLoved(track.name));
    showAppSnackBar(root, content: Text(message));
  }

  void _copyText(BuildContext context, String text) {
    final rootContext = Navigator.of(context, rootNavigator: true).context;
    Navigator.pop(context);
    copyTrackText(rootContext, text);
  }

  void _copyLink(BuildContext context, ServiceTrackLink link) {
    final rootContext = Navigator.of(context, rootNavigator: true).context;
    Navigator.pop(context);
    Clipboard.setData(ClipboardData(text: link.webUrl));
    showAppSnackBar(
      rootContext,
      content: Text(rootContext.l10n.trackCopiedToClipboard),
    );
  }

  Future<void> _goToAlbum(BuildContext context) async {
    final navigationContext = Navigator.of(
      context,
      rootNavigator: true,
    ).context;
    Navigator.pop(context);
    onAction?.call(SuggestionAction.opened);
    await navigateToTrackAlbum(navigationContext, track);
  }

  Future<void> _playLocal(BuildContext context, WidgetRef ref) async {
    final rootContext = Navigator.of(context, rootNavigator: true).context;
    Navigator.pop(context);
    final played = await playLocalIfAvailable(rootContext, ref, track);
    if (!played && rootContext.mounted) {
      showAppSnackBar(
        rootContext,
        content: Text(rootContext.l10n.snackbarFileNotFound),
      );
    }
  }
}
