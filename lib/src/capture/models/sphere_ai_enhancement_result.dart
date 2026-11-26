class SphereAiEnhancementResult {
  const SphereAiEnhancementResult({
    required this.originalPath,
    required this.enhancedPath,
    required this.reportPath,
    required this.width,
    required this.height,
    required this.status,
    required this.requestId,
    required this.usage,
    required this.leftRightMeanDifference,
    required this.validationWarnings,
  });

  final String originalPath;
  final String enhancedPath;
  final String reportPath;
  final int width;
  final int height;
  final String status;
  final String? requestId;
  final Map<String, dynamic>? usage;
  final double leftRightMeanDifference;
  final List<String> validationWarnings;

  bool get isApproved => status == 'VALIDATED' && validationWarnings.isEmpty;
}
