import 'package:flutter/material.dart';

import '../../guidance/sphere_capture_guide.dart';

class SphereCoveragePanel extends StatelessWidget {
  final SphereCaptureGuide guide;
  final String? activeTargetId;
  final bool activeTargetAligned;

  const SphereCoveragePanel({
    super.key,
    required this.guide,
    required this.activeTargetId,
    required this.activeTargetAligned,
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

          const SizedBox(height: 8),
          Row(
            children: [
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: activeTargetAligned ? Colors.green : Colors.amber,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                activeTargetAligned ? 'Alvo atual alinhado' : 'Alvo atual',
                style: const TextStyle(color: Colors.white70, fontSize: 11),
              ),
            ],
          ),

          const SizedBox(height: 8),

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
                for (final target in targets) _buildTargetMarker(target),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTargetMarker(SphereCaptureTarget target) {
    final captured = guide.isCaptured(target.id);
    final active = target.id == activeTargetId;
    final activeColor = activeTargetAligned ? Colors.green : Colors.amber;
    final number = guide.targets.indexOf(target) + 1;

    return Container(
      width: 25,
      height: 25,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: active
            ? activeColor
            : captured
            ? Colors.greenAccent.withValues(alpha: 0.25)
            : Colors.white.withValues(alpha: 0.08),
        border: Border.all(
          color: active
              ? activeColor
              : captured
              ? Colors.greenAccent
              : Colors.white38,
        ),
      ),
      child: Text(
        '$number',
        style: TextStyle(
          color: active
              ? Colors.black87
              : captured
              ? Colors.greenAccent
              : Colors.white70,
          fontSize: 10,
          fontWeight: active ? FontWeight.w800 : FontWeight.w600,
        ),
      ),
    );
  }
}
