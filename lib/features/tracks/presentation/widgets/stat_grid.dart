import 'package:material_ui/material_ui.dart';

/// A ride's stat tiles, two to a row, all the same height — the Stats tab's
/// grid, and its estimated power's.
class StatGrid extends StatelessWidget {
  const StatGrid({super.key, required this.tiles});

  final List<Widget> tiles;

  /// Each row's height (the tiles' value scales to fit it).
  static const double rowHeight = 100;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var i = 0; i < tiles.length; i += 2) ...[
        SizedBox(
          height: rowHeight,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: tiles[i]),
              const SizedBox(width: 8),
              Expanded(
                child: i + 1 < tiles.length
                    ? tiles[i + 1]
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
      ],
    ],
  );
}
