import 'package:flutter/material.dart';

import '../../guidance/sphere_capture_guide.dart';

class SphereCoveragePanel extends StatelessWidget {
  final SphereCaptureGuide guide;
  final String? activeTargetId;

  const SphereCoveragePanel({
    super.key,
    required this.guide,
    required this.activeTargetId,
  });

  @override
  Widget build(BuildContext context) {
    final elevations =
        guide.targets.map((target) => target.elevation).toSet().toList()
          ..sort((a, b) => b.compareTo(a));

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Cobertura da captura',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text(
                '${guide.capturedCount}/${guide.totalCount}',
                style: const TextStyle(color: Colors.white70),
              ),
            ],
          ),

          const SizedBox(height: 8),

          LinearProgressIndicator(
            value: guide.progress,
            minHeight: 5,
            borderRadius: BorderRadius.circular(8),
            backgroundColor: Colors.white24,
            color: Colors.greenAccent,
          ),

          const SizedBox(height: 12),

          Expanded(
            child: ListView.builder(
              padding: EdgeInsets.zero,
              itemCount: elevations.length,
              itemBuilder: (context, index) {
                final elevation = elevations[index];

                return _buildRing(
                  '${elevation.toStringAsFixed(0)}°',
                  elevation,
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRing(String label, double elevation) {
    final targets = guide.targets
        .where((target) => target.elevation == elevation)
        .toList();

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 45,
            child: Text(
              label,
              style: const TextStyle(color: Colors.white70, fontSize: 11),
            ),
          ),

          Expanded(
            child: Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                for (final target in targets)
                  Icon(_iconFor(target), size: 17, color: _colorFor(target)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  IconData _iconFor(SphereCaptureTarget target) {
    if (guide.isCaptured(target.id)) {
      return Icons.check_circle;
    }

    if (target.id == activeTargetId) {
      return Icons.radio_button_checked;
    }

    return Icons.radio_button_unchecked;
  }

  Color _colorFor(SphereCaptureTarget target) {
    if (guide.isCaptured(target.id)) {
      return Colors.greenAccent;
    }

    if (target.id == activeTargetId) {
      return Colors.orangeAccent;
    }

    return Colors.white54;
  }
}
