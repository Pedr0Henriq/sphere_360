import 'dart:math' as math;
import 'dart:typed_data';

import '../guidance/sphere_capture_guide.dart';
import '../../orientation/sphere_orientation.dart';
import 'camera_geometry.dart';
import '../optimization/sphere_capture_optimizer.dart';

class CaptureOverlapPair {
  const CaptureOverlapPair({
    required this.firstId,
    required this.secondId,
    required this.sharedSamples,
    required this.firstSamples,
    required this.secondSamples,
    required this.sharedOverSmaller,
    required this.isEdge,
    required this.sharedAreaSteradians,
  });

  final String firstId;
  final String secondId;
  final int sharedSamples;
  final int firstSamples;
  final int secondSamples;
  final double sharedOverSmaller;
  final bool isEdge;
  final double sharedAreaSteradians;
}

class CaptureOverlapReport {
  const CaptureOverlapReport({
    required this.pairs,
    required this.edgeCount,
    required this.connectedComponents,
    required this.components,
    required this.isolatedIds,
    required this.neighborCounts,
    required this.criticalPairs,
  });

  final List<CaptureOverlapPair> pairs;
  final int edgeCount;
  final int connectedComponents;
  final List<List<String>> components;
  final List<String> isolatedIds;
  final Map<String, int> neighborCounts;
  final List<String> criticalPairs;

  double? get minimumEdgeOverlap => pairs
      .where((pair) => pair.isEdge)
      .map((pair) => pair.sharedOverSmaller)
      .fold<double?>(
        null,
        (minimum, value) => minimum == null ? value : math.min(minimum, value),
      );
}

class CaptureOverlapAnalyzer {
  const CaptureOverlapAnalyzer({required this.validator});

  final SphericalCoverageValidator validator;

  CaptureOverlapReport analyze({
    required List<SphereCaptureTarget> targets,
    required List<SphereOrientation> orientations,
    double minimumPairOverlap = 0.25,
  }) {
    if (targets.length != orientations.length) {
      throw ArgumentError('targets e orientations devem ter o mesmo tamanho');
    }
    final sampleCount = validator.samples.directions.length;
    final wordCount = (sampleCount + 31) >> 5;
    final masks = List<Uint32List>.generate(targets.length, (i) {
      final bits = Uint32List(wordCount);
      for (final sampleIndex in validator.coverageMaskFor(orientations[i])) {
        bits[sampleIndex >> 5] |= 1 << (sampleIndex & 31);
      }
      return bits;
    });
    final maskCounts = Int32List(targets.length);
    for (var i = 0; i < targets.length; i++) {
      var count = 0;
      final bits = masks[i];
      for (var w = 0; w < wordCount; w++) {
        count += _popcount32(bits[w]);
      }
      maskCounts[i] = count;
    }
    final pairs = <CaptureOverlapPair>[];
    final adjacency = List.generate(targets.length, (_) => <int>{});
    for (var left = 0; left < targets.length; left++) {
      final leftBits = masks[left];
      final leftCount = maskCounts[left];
      for (var right = left + 1; right < targets.length; right++) {
        final rightBits = masks[right];
        final rightCount = maskCounts[right];
        final smaller = math.min(leftCount, rightCount);
        var shared = 0;
        for (var w = 0; w < wordCount; w++) {
          final both = leftBits[w] & rightBits[w];
          if (both != 0) shared += _popcount32(both);
        }
        final ratio = smaller == 0 ? 0.0 : shared / smaller;
        final edge = ratio >= minimumPairOverlap;
        pairs.add(
          CaptureOverlapPair(
            firstId: targets[left].id,
            secondId: targets[right].id,
            sharedSamples: shared,
            firstSamples: leftCount,
            secondSamples: rightCount,
            sharedOverSmaller: ratio,
            isEdge: edge,
            sharedAreaSteradians: samplesArea(shared, sampleCount),
          ),
        );
        if (edge) {
          adjacency[left].add(right);
          adjacency[right].add(left);
        }
      }
    }
    final components = <List<String>>[];
    final visited = <int>{};
    for (var start = 0; start < targets.length; start++) {
      if (visited.contains(start)) continue;
      final queue = <int>[start];
      visited.add(start);
      final component = <String>[];
      while (queue.isNotEmpty) {
        final current = queue.removeLast();
        component.add(targets[current].id);
        for (final neighbor in adjacency[current]) {
          if (visited.add(neighbor)) queue.add(neighbor);
        }
      }
      components.add(List.unmodifiable(component));
    }
    final criticalPairs = <String>[];
    for (var index = 0; index < pairs.length; index++) {
      if (!pairs[index].isEdge) continue;
      final left = targets.indexWhere(
        (target) => target.id == pairs[index].firstId,
      );
      final right = targets.indexWhere(
        (target) => target.id == pairs[index].secondId,
      );
      adjacency[left].remove(right);
      adjacency[right].remove(left);
      if (_componentCount(adjacency) > 1) {
        criticalPairs.add('${pairs[index].firstId}|${pairs[index].secondId}');
      }
      adjacency[left].add(right);
      adjacency[right].add(left);
    }
    return CaptureOverlapReport(
      pairs: List.unmodifiable(pairs),
      edgeCount: pairs.where((pair) => pair.isEdge).length,
      connectedComponents: components.length,
      components: List.unmodifiable(components),
      isolatedIds: List.unmodifiable([
        for (var index = 0; index < targets.length; index++)
          if (adjacency[index].isEmpty) targets[index].id,
      ]),
      neighborCounts: Map.unmodifiable({
        for (var index = 0; index < targets.length; index++)
          targets[index].id: adjacency[index].length,
      }),
      criticalPairs: List.unmodifiable(criticalPairs),
    );
  }

  int _componentCount(List<Set<int>> adjacency) {
    final visited = <int>{};
    var components = 0;
    for (var start = 0; start < adjacency.length; start++) {
      if (!visited.add(start)) continue;
      components++;
      final queue = <int>[start];
      while (queue.isNotEmpty) {
        for (final neighbor in adjacency[queue.removeLast()]) {
          if (visited.add(neighbor)) queue.add(neighbor);
        }
      }
    }
    return components;
  }
}

class SphericalCapturePlannerConfig {
  const SphericalCapturePlannerConfig({
    required this.horizontalFovDegrees,
    required this.verticalFovDegrees,
    this.targetOverlap = 0.30,
    this.angularToleranceDegrees = 3,
    this.rollUncertaintyDegrees = 0,
    this.sampleCount = 4096,
    this.minimumCoveragePercent = 99.5,
    this.minimumRobustCoveragePercent = 98,
    this.minimumPairOverlap = 0.25,
    this.maximumPhotographs = 28,
    this.maximumCandidates = 2500,
  });

  final double horizontalFovDegrees;
  final double verticalFovDegrees;
  final double targetOverlap;
  final double angularToleranceDegrees;
  final double rollUncertaintyDegrees;
  final int sampleCount;
  final double minimumCoveragePercent;
  final double minimumRobustCoveragePercent;
  final double minimumPairOverlap;
  final int maximumPhotographs;
  final int maximumCandidates;
}

class SphericalCaptureTargetPlan {
  const SphericalCaptureTargetPlan({
    required this.id,
    required this.ring,
    required this.heading,
    required this.elevation,
    required this.orientation,
  });

  final String id;
  final String ring;
  final double heading;
  final double elevation;
  final SphereOrientation orientation;
}

class SphericalCapturePlan {
  const SphericalCapturePlan({
    required this.id,
    required this.targets,
    required this.nominal,
    required this.robust,
    required this.overlap,
    required this.valid,
    required this.evaluatedCandidates,
    required this.rejectedCandidates,
    required this.rejectionReasons,
    required this.geometry,
  });

  final String id;
  final List<SphericalCaptureTargetPlan> targets;
  final SphericalCoverageResult nominal;
  final SphericalCoverageResult robust;
  final CaptureOverlapReport overlap;
  final bool valid;
  final int evaluatedCandidates;
  final int rejectedCandidates;
  final Map<String, int> rejectionReasons;
  final CameraGeometry geometry;

  int get photographCount => targets.length;
}

/// Planejador determinístico por famílias finitas de anéis.
///
/// A busca não é uma prova de mínimo global: ela enumera níveis, contagens e
/// deslocamentos dentro dos limites configurados e valida cada candidato por
/// amostragem esférica. Isso torna o resultado reproduzível e auditável.
class SphericalCapturePlanner {
  SphericalCapturePlanner(this.config)
    : geometry = CameraGeometry(
        horizontalFovDegrees: config.horizontalFovDegrees,
        verticalFovDegrees: config.verticalFovDegrees,
      ),
      validator = SphericalCoverageValidator(
        geometry: CameraGeometry(
          horizontalFovDegrees: config.horizontalFovDegrees,
          verticalFovDegrees: config.verticalFovDegrees,
        ),
        sampling: SphericalSamplingConfig(sampleCount: config.sampleCount),
      );

  final SphericalCapturePlannerConfig config;
  final CameraGeometry geometry;
  final SphericalCoverageValidator validator;

  /// Configuração experimental conhecida, sem executar a busca combinatória.
  /// A ordem é zênite, anel superior, anel inferior e nadir.
  SphericalCapturePlan compact13({double initialHeading = 0}) {
    final values = <(String, String, double, double)>[
      ('zenith', 'zenith', initialHeading, 90),
      ('upper_0', 'upper', initialHeading + 30, 30),
      ('upper_1', 'upper', initialHeading + 90, 30),
      ('upper_2', 'upper', initialHeading + 150, 30),
      ('upper_3', 'upper', initialHeading + 210, 30),
      ('upper_4', 'upper', initialHeading + 270, 30),
      ('upper_5', 'upper', initialHeading + 330, 30),
      ('lower_0', 'lower', initialHeading, -30),
      ('lower_1', 'lower', initialHeading + 72, -30),
      ('lower_2', 'lower', initialHeading + 144, -30),
      ('lower_3', 'lower', initialHeading + 216, -30),
      ('lower_4', 'lower', initialHeading + 288, -30),
      ('nadir', 'nadir', initialHeading, -90),
    ];
    return _evaluate('compact13', [
      for (final value in values)
        _target('compact13_${value.$1}', value.$2, value.$3, value.$4),
    ]);
  }

  SphericalCapturePlan structured16({double initialHeading = 0}) {
    final raw = <SphericalCaptureTargetPlan>[];
    void addRing(String ring, double elevation, int count) {
      for (var index = 0; index < count; index++) {
        final heading = _heading(initialHeading + index * 360 / count);
        raw.add(
          _target('structured16_${ring}_$index', ring, heading, elevation),
        );
      }
    }

    addRing('upper', 45, 4);
    addRing('horizon', 0, 6);
    addRing('lower', -45, 4);
    raw.add(_target('structured16_zenith', 'zenith', initialHeading, 90));
    raw.add(_target('structured16_nadir', 'nadir', initialHeading, -90));
    return _evaluate('structured16', raw);
  }

  /// Fixed 8 + 4 + 4 layout used by the guided UI.
  SphericalCapturePlan guided16({double initialHeading = 0}) {
    final raw = <SphericalCaptureTargetPlan>[];
    void addRing(String ring, double elevation, List<double> headings) {
      for (var index = 0; index < headings.length; index++) {
        final heading = _heading(initialHeading + headings[index]);
        raw.add(_target('guided16_${ring}_$index', ring, heading, elevation));
      }
    }

    addRing('central', 0, const [0, 45, 90, 135, 180, 225, 270, 315]);
    addRing('upper', 50, const [0, 90, 180, 270]);
    addRing('lower', -50, const [45, 135, 225, 315]);
    return _evaluate('guided16', raw);
  }

  SphericalCapturePlan? findBest({double initialHeading = 0}) {
    final candidates = _generateCandidates(
      initialHeading,
    ).take(config.maximumCandidates).toList(growable: false);
    // Ordena por menor quantidade de fotos para encerrar assim que o menor
    // número válido de fotos for totalmente explorado.
    candidates.sort((a, b) => a.length.compareTo(b.length));

    SphericalCapturePlan? best;
    var evaluated = 0;
    var validCandidates = 0;
    final reasons = <String, int>{};
    for (final candidate in candidates) {
      if (best != null && candidate.length > best.photographCount) {
        break;
      }
      evaluated++;
      final orientations = [for (final target in candidate) target.orientation];
      final nominal = validator.validate(orientations);
      if (nominal.coveragePercent < config.minimumCoveragePercent) {
        reasons['nominalCoverage'] = (reasons['nominalCoverage'] ?? 0) + 1;
        continue;
      }

      final robust = validator.validate(
        orientations,
        orientationPerturbationDegrees: config.angularToleranceDegrees,
        rollPerturbationDegrees: config.rollUncertaintyDegrees,
      );
      if (robust.coveragePercent < config.minimumRobustCoveragePercent) {
        reasons['robustCoverage'] = (reasons['robustCoverage'] ?? 0) + 1;
        continue;
      }

      // Se já temos um plano válido com a mesma quantidade de fotos e cobertura
      // robusta estritamente maior, não precisamos rodar a análise de grafo.
      if (best != null &&
          candidate.length == best.photographCount &&
          robust.coveragePercent < best.robust.coveragePercent) {
        continue;
      }

      final overlap = CaptureOverlapAnalyzer(validator: validator).analyze(
        targets: [
          for (final target in candidate)
            SphereCaptureTarget(
              id: target.id,
              heading: target.heading,
              elevation: target.elevation,
            ),
        ],
        orientations: orientations,
        minimumPairOverlap: config.minimumPairOverlap,
      );
      if (overlap.connectedComponents != 1) {
        reasons['disconnectedGraph'] = (reasons['disconnectedGraph'] ?? 0) + 1;
        continue;
      }
      if (overlap.isolatedIds.isNotEmpty) {
        reasons['isolatedPhotographs'] =
            (reasons['isolatedPhotographs'] ?? 0) + 1;
        continue;
      }

      final plan = SphericalCapturePlan(
        id: 'rings_$evaluated',
        targets: List.unmodifiable(candidate),
        nominal: nominal,
        robust: robust,
        overlap: overlap,
        valid: true,
        evaluatedCandidates: 1,
        rejectedCandidates: 0,
        rejectionReasons: const {},
        geometry: geometry,
      );
      validCandidates++;
      if (best == null || _isBetter(plan, best)) best = plan;
    }
    if (best == null) return null;
    return SphericalCapturePlan(
      id: best.id,
      targets: best.targets,
      nominal: best.nominal,
      robust: best.robust,
      overlap: best.overlap,
      valid: true,
      evaluatedCandidates: evaluated,
      rejectedCandidates: evaluated - validCandidates,
      rejectionReasons: Map.unmodifiable(reasons),
      geometry: geometry,
    );
  }

  List<SphericalCapturePlan?> compare({
    Iterable<int> maximums = const [12, 14, 16, 18, 20, 24, 28],
    double initialHeading = 0,
  }) {
    return [
      for (final maximum in maximums)
        SphericalCapturePlanner(
          SphericalCapturePlannerConfig(
            horizontalFovDegrees: config.horizontalFovDegrees,
            verticalFovDegrees: config.verticalFovDegrees,
            targetOverlap: config.targetOverlap,
            angularToleranceDegrees: config.angularToleranceDegrees,
            rollUncertaintyDegrees: config.rollUncertaintyDegrees,
            sampleCount: config.sampleCount,
            minimumCoveragePercent: config.minimumCoveragePercent,
            minimumRobustCoveragePercent: config.minimumRobustCoveragePercent,
            minimumPairOverlap: config.minimumPairOverlap,
            maximumPhotographs: maximum,
            maximumCandidates: config.maximumCandidates,
          ),
        ).findBest(initialHeading: initialHeading),
    ];
  }

  List<List<SphericalCaptureTargetPlan>> _generateCandidates(
    double initialHeading,
  ) {
    final candidates = <List<SphericalCaptureTargetPlan>>[];
    final levels = [30.0, 45.0, 60.0];
    for (var mask = 1; mask < 1 << levels.length; mask++) {
      final selected = [
        for (var index = 0; index < levels.length; index++)
          if ((mask & (1 << index)) != 0) levels[index],
      ];
      for (final includeHorizon in [false, true]) {
        final elevations = [
          ...selected.map((value) => -value).toList().reversed,
          if (includeHorizon) 0.0,
          ...selected,
        ];
        final countOptions = [
          for (final elevation in elevations) _countOptions(elevation),
        ];
        _enumerateCounts(
          elevations,
          countOptions,
          0,
          const [],
          initialHeading,
          candidates,
        );
      }
    }
    return candidates;
  }

  void _enumerateCounts(
    List<double> elevations,
    List<List<int>> options,
    int index,
    List<int> counts,
    double initialHeading,
    List<List<SphericalCaptureTargetPlan>> output,
  ) {
    if (output.length >= config.maximumCandidates) return;
    if (index == options.length) {
      final total = 2 + counts.fold<int>(0, (sum, value) => sum + value);
      if (total > config.maximumPhotographs) return;
      final targets = <SphericalCaptureTargetPlan>[
        _target('zenith', 'zenith', initialHeading, 90),
      ];
      for (var ring = 0; ring < elevations.length; ring++) {
        final count = counts[ring];
        final offset = ring.isEven ? 0.0 : 0.5;
        for (var item = 0; item < count; item++) {
          targets.add(
            _target(
              'ring_${elevations[ring]}_$item',
              'ring_${elevations[ring]}',
              _heading(initialHeading + (item + offset) * 360 / count),
              elevations[ring],
            ),
          );
        }
      }
      targets.add(_target('nadir', 'nadir', initialHeading, -90));
      output.add(List.unmodifiable(targets));
      return;
    }
    for (final option in options[index]) {
      if (output.length >= config.maximumCandidates) return;
      _enumerateCounts(
        elevations,
        options,
        index + 1,
        [...counts, option],
        initialHeading,
        output,
      );
    }
  }

  List<int> _countOptions(double elevation) {
    if (elevation.abs() >= 89) return const [1];
    final base =
        (360 *
                math.cos(elevation * math.pi / 180) /
                (config.horizontalFovDegrees * (1 - config.targetOverlap)))
            .ceil();
    return {
      math.max(1, base - 1),
      base,
      base + 1,
    }.where((count) => count <= 12).toList();
  }

  SphericalCaptureTargetPlan _target(
    String id,
    String ring,
    double heading,
    double elevation,
  ) {
    return SphericalCaptureTargetPlan(
      id: id,
      ring: ring,
      heading: _heading(heading),
      elevation: elevation,
      orientation: SphereCaptureOptimizer.orientationForDirection(
        heading: heading,
        elevation: elevation,
      ),
    );
  }

  SphericalCapturePlan _evaluate(
    String id,
    List<SphericalCaptureTargetPlan> targets,
  ) {
    final orientations = [for (final target in targets) target.orientation];
    final nominal = validator.validate(orientations);
    final robust = validator.validate(
      orientations,
      orientationPerturbationDegrees: config.angularToleranceDegrees,
      rollPerturbationDegrees: config.rollUncertaintyDegrees,
    );
    final overlap = CaptureOverlapAnalyzer(validator: validator).analyze(
      targets: [
        for (final target in targets)
          SphereCaptureTarget(
            id: target.id,
            heading: target.heading,
            elevation: target.elevation,
          ),
      ],
      orientations: orientations,
      minimumPairOverlap: config.minimumPairOverlap,
    );
    return SphericalCapturePlan(
      id: id,
      targets: List.unmodifiable(targets),
      nominal: nominal,
      robust: robust,
      overlap: overlap,
      valid:
          nominal.coveragePercent >= config.minimumCoveragePercent &&
          robust.coveragePercent >= config.minimumRobustCoveragePercent &&
          overlap.connectedComponents == 1 &&
          overlap.isolatedIds.isEmpty,
      evaluatedCandidates: 1,
      rejectedCandidates: 0,
      rejectionReasons: const {},
      geometry: geometry,
    );
  }

  bool _isBetter(SphericalCapturePlan candidate, SphericalCapturePlan current) {
    if (candidate.photographCount != current.photographCount) {
      return candidate.photographCount < current.photographCount;
    }
    if (candidate.robust.coveragePercent != current.robust.coveragePercent) {
      return candidate.robust.coveragePercent > current.robust.coveragePercent;
    }
    return (candidate.overlap.minimumEdgeOverlap ?? 0) >
        (current.overlap.minimumEdgeOverlap ?? 0);
  }

  static double _heading(double value) => (value % 360 + 360) % 360;
}

double samplesArea(int sharedSamples, int totalSamples) =>
    totalSamples == 0 ? 0 : sharedSamples / totalSamples * 4 * math.pi;

int _popcount32(int value) {
  var v = value - ((value >>> 1) & 0x55555555);
  v = (v & 0x33333333) + ((v >>> 2) & 0x33333333);
  return (((v + (v >>> 4)) & 0x0f0f0f0f) * 0x01010101) >>> 24;
}
