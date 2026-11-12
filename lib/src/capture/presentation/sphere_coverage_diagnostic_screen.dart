import 'package:flutter/material.dart';

import '../optimization/sphere_capture_optimizer.dart';

class SphereCoverageScenario {
  const SphereCoverageScenario({
    required this.name,
    required this.horizontalFov,
    required this.verticalFov,
  });

  final String name;
  final double horizontalFov;
  final double verticalFov;
}

class SphereCoverageDiagnosticScreen extends StatefulWidget {
  const SphereCoverageDiagnosticScreen({super.key});

  static const scenarios = [
    SphereCoverageScenario(
      name: 'Câmera principal',
      horizontalFov: 56.28,
      verticalFov: 70.98,
    ),
    SphereCoverageScenario(
      name: 'Ultrawide POCO X5 Pro',
      horizontalFov: 79.10,
      verticalFov: 95.51,
    ),
  ];

  @override
  State<SphereCoverageDiagnosticScreen> createState() =>
      _SphereCoverageDiagnosticScreenState();
}

class _SphereCoverageDiagnosticScreenState
    extends State<SphereCoverageDiagnosticScreen> {
  SphereCoverageScenario _scenario =
      SphereCoverageDiagnosticScreen.scenarios.last;
  List<SphereCapturePlan>? _plans;
  List<SphereCaptureValidationReport>? _validations;
  bool _isCalculating = false;

  Future<void> _calculate() async {
    setState(() => _isCalculating = true);
    await Future<void>.delayed(Duration.zero);

    final optimizer = SphereCaptureOptimizer(
      horizontalFov: _scenario.horizontalFov,
      verticalFov: _scenario.verticalFov,
      desiredOverlap: 0.25,
      minimumPairOverlap: 0.25,
      sampleCount: 1024,
      candidateCount: 192,
      minimumCoverage: 0.995,
    );
    final plans = optimizer.compare();
    final validations = [
      for (final plan in plans)
        optimizer.validate(plan, sampleCounts: const [4096]).single,
    ];

    if (!mounted) return;
    setState(() {
      _plans = plans;
      _validations = validations;
      _isCalculating = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final plans = _plans;
    final validations = _validations;

    return Scaffold(
      appBar: AppBar(title: const Text('Planos de cobertura esférica')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          DropdownButtonFormField<SphereCoverageScenario>(
            initialValue: _scenario,
            decoration: const InputDecoration(labelText: 'Câmera'),
            items: [
              for (final scenario in SphereCoverageDiagnosticScreen.scenarios)
                DropdownMenuItem(value: scenario, child: Text(scenario.name)),
            ],
            onChanged: _isCalculating
                ? null
                : (scenario) {
                    if (scenario == null) return;
                    setState(() {
                      _scenario = scenario;
                      _plans = null;
                      _validations = null;
                    });
                  },
          ),
          const SizedBox(height: 8),
          Text(
            'FOV: ${_scenario.horizontalFov.toStringAsFixed(2)}° × '
            '${_scenario.verticalFov.toStringAsFixed(2)}°',
          ),
          const SizedBox(height: 12),
          ElevatedButton(
            onPressed: _isCalculating ? null : _calculate,
            child: Text(_isCalculating ? 'Calculando...' : 'Comparar planos'),
          ),
          if (_isCalculating) const LinearProgressIndicator(),
          if (plans != null) ...[
            const SizedBox(height: 16),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                columns: const [
                  DataColumn(label: Text('Fotos')),
                  DataColumn(label: Text('Cobertura')),
                  DataColumn(label: Text('Validação 4096')),
                  DataColumn(label: Text('Sobreposição')),
                  DataColumn(label: Text('Descoberta')),
                  DataColumn(label: Text('Comp.')),
                  DataColumn(label: Text('Arestas')),
                  DataColumn(label: Text('Mín. par')),
                  DataColumn(label: Text('Válido')),
                ],
                rows: [
                  for (var index = 0; index < plans.length; index++)
                    DataRow(
                      cells: [
                        DataCell(Text('${plans[index].targetCount}')),
                        DataCell(
                          Text(
                            '${plans[index].report.coveragePercent.toStringAsFixed(1)}%',
                          ),
                        ),
                        DataCell(
                          Text(
                            '${validations![index].report.coveragePercent.toStringAsFixed(1)}%',
                          ),
                        ),
                        DataCell(
                          Text(
                            '${plans[index].report.overlapPercent.toStringAsFixed(1)}%',
                          ),
                        ),
                        DataCell(
                          Text(
                            '${plans[index].report.uncoveredPercent.toStringAsFixed(1)}%',
                          ),
                        ),
                        DataCell(
                          Text('${plans[index].graph.connectedComponents}'),
                        ),
                        DataCell(Text('${plans[index].graph.edgeCount}')),
                        DataCell(
                          Text(
                            plans[index].graph.minimumConnectedOverlap == null
                                ? '—'
                                : '${(plans[index].graph.minimumConnectedOverlap! * 100).toStringAsFixed(1)}%',
                          ),
                        ),
                        DataCell(Text(plans[index].isValid ? 'sim' : 'não')),
                      ],
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Válido exige cobertura mínima de 99,5%, sobreposição mínima '
              'de 25% entre pares adjacentes e grafo conectado. A heurística '
              'não garante ótimo global.',
            ),
          ],
        ],
      ),
    );
  }
}
