import 'dart:math';

// Exponential backoff with jitter, so many phones do not retry together
class RetryPolicy {
  const RetryPolicy({
    this.firstDelay = const Duration(seconds: 1),
    this.longestDelay = const Duration(seconds: 8),
    this.totalTime = const Duration(seconds: 90),
  });

  final Duration firstDelay;
  final Duration longestDelay;
  final Duration totalTime;

  Duration delayFor(int attempt, Random random) {
    final growth = firstDelay.inMilliseconds * pow(2, min(attempt, 16));
    final capped = min(growth, longestDelay.inMilliseconds);
    return Duration(
      milliseconds: (capped * (0.75 + random.nextDouble() / 4)).round(),
    );
  }
}
