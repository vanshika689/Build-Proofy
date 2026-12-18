import 'package:connectivity_plus/connectivity_plus.dart';

// Whether Android has any network with internet access. Only asked after a
// failed request, because a working connection, such as through USB, matters more
typedef NetworkCheck = Future<bool> Function();

Future<bool> phoneHasNetwork() async {
  try {
    final types = await Connectivity().checkConnectivity();
    return types.any((type) => type != ConnectivityResult.none);
  } on Exception {
    // Unknown is treated as connected, so a server problem is never hidden
    return true;
  }
}
