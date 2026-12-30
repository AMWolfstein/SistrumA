part of 'home_tab.dart';

/// Opens the download queue: Mornye's desktop sidebar page, otherwise the
/// Library's Downloads page.
void _openHomeDownloads(BuildContext context) {
  if (ShellNavigationService.requestLibraryLink('downloads')) return;
  pushPage<void>(
    context,
    (_) => const Scaffold(body: QueueTab(librarySection: 'downloads')),
  );
}

/// What changed since the last visit, and what a press on each part opens:
/// songs added and songs downloading. Empty while neither is true.
List<(String, VoidCallback)> _homeStatusParts(
  BuildContext context,
  WidgetRef ref,
) {
  final l10n = context.l10n;
  final arrivals = ref.watch(homeArrivalsProvider);
  final downloading = ref.watch(homeActiveDownloadsProvider);
  return [
    if (arrivals.count > 0)
      (
        arrivals.sinceYesterday
            ? l10n.homeStatusAddedSinceYesterday(arrivals.count)
            : l10n.homeStatusAddedSinceLastVisit(arrivals.count),
        () => ShellNavigationService.requestTab(ShellTab.library),
      ),
    if (downloading > 0)
      (
        l10n.homeStatusDownloading(downloading),
        () => _openHomeDownloads(context),
      ),
  ];
}

/// One quiet line under Home's greeting with the [_homeStatusParts].
class _HomeStatusLine extends ConsumerWidget {
  const _HomeStatusLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final parts = _homeStatusParts(context, ref);
    final inset = _homeDesktop(context)
        ? _homeCoversStart
        : (context.isMornye ? mornyePageMargin() : 24) +
              homeContentInset(context);
    return _HomeFold(
      fadesIn: false,
      // Each part's press area reaches 4 past its text.
      padding: EdgeInsets.fromLTRB(inset - 4, 0, inset - 4, 4),
      child: parts.isEmpty
          ? null
          : _HomeTabState._resizeSection(
              AppMotion.surface(context),
              _HomeStatusParts(parts: parts),
            ),
    );
  }
}

/// The parts at their own widths while they fit, otherwise each shortened
/// in proportion to its length.
class _HomeStatusParts extends StatelessWidget {
  const _HomeStatusParts({required this.parts});

  final List<(String, VoidCallback)> parts;

  /// The same part keeps its place by its words, so only its count rolls.
  static Key _partKey(String label) =>
      ValueKey(label.replaceAll(RegExp('[0-9]'), ''));

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // Secondary text on a computer is 13 pt, as under the matched shelves.
    final desktop = _homeMornyeDesktop(context);
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(
      color: colorScheme.onSurfaceVariant,
      fontSize: desktop ? 13 : null,
      letterSpacing: desktop ? 0 : null,
    );
    const separator = ' · ';
    double widthOf(String text) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final widths = [for (final (label, _) in parts) widthOf(label) + 8];
        final total =
            widths.fold(0.0, (sum, width) => sum + width) +
            (parts.length - 1) * widthOf(separator);
        final fits = total <= constraints.maxWidth;
        return Row(
          children: [
            for (final (index, (label, onTap)) in parts.indexed) ...[
              if (index > 0)
                ExcludeSemantics(child: Text(separator, style: style)),
              if (fits)
                _HomeStatusPart(
                  key: _partKey(label),
                  label: label,
                  style: style,
                  onTap: onTap,
                )
              else
                Flexible(
                  key: _partKey(label),
                  flex: widths[index].ceil(),
                  child: _HomeStatusPart(
                    label: label,
                    style: style,
                    onTap: onTap,
                  ),
                ),
            ],
          ],
        );
      },
    );
  }
}

class _HomeStatusPart extends StatelessWidget {
  const _HomeStatusPart({
    super.key,
    required this.label,
    required this.style,
    required this.onTap,
  });

  final String label;
  final TextStyle? style;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final text = RollingCountText(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
    if (context.isMornye) {
      return CupertinoButton(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        minimumSize: const Size(0, 32),
        onPressed: onTap,
        child: text,
      );
    }
    // A Material phone gives each part a full touch target.
    final phone = _homeMaterialPhone(context);
    return Semantics(
      button: true,
      child: PhonePressable(
        builder: (context, onPress) => InkWell(
          borderRadius: phone ? null : BorderRadius.circular(8),
          customBorder: phone ? const StadiumBorder() : null,
          onTap: onTap,
          onHighlightChanged: onPress,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: phone ? context.tokens.minTouchTarget : 32,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Align(
                widthFactor: 1,
                heightFactor: 1,
                alignment: AlignmentDirectional.centerStart,
                child: text,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
