class SpherePanoramaResult {
  const SpherePanoramaResult({
    required this.path,
    required this.width,
    required this.height,
    required this.coveragePercent,
    required this.reportPath,
    required this.warnings,
    this.maxPath,
  });

  final String path;
  final int width;
  final int height;
  final double coveragePercent;
  final String reportPath;
  final List<String> warnings;
  final String? maxPath;

  factory SpherePanoramaResult.fromMap(Map<String, dynamic> map) {
    return SpherePanoramaResult(
      path: map['path'] as String,
      width: (map['width'] as num).toInt(),
      height: (map['height'] as num).toInt(),
      coveragePercent: (map['coveragePercent'] as num).toDouble(),
      reportPath: map['reportPath'] as String,
      warnings: List<String>.unmodifiable(
        (map['warnings'] as List? ?? const []).cast<String>(),
      ),
      maxPath: map['maxPath'] as String?,
    );
  }
}
