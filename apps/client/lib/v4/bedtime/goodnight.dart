import '../providers.dart';
import 'scheduler.dart';

/// A user-approved request may populate the local cache. Failure leaves an
/// existing message alone, and the scheduler always has a local fallback.
Future<bool> cacheGoodnight(
  BedtimeScheduler scheduler,
  BedtimeWindow window,
  AIProvider provider,
  AIRequest approved,
) async {
  if (!approved.allowTransfer) return false;
  try {
    final output = StringBuffer();
    await for (final fragment in provider.streamReply(approved)) {
      output.write(fragment);
      if (output.length > 500) return false;
    }
    await scheduler.saveGoodnight(window, output.toString());
    return true;
  } on ProviderError {
    return false;
  } on FormatException {
    return false;
  }
}
