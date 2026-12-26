import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

// Android can deliver a link while the app is still starting and nothing
// listens yet. The link is kept and opened after the first page
class EarlyLinks with WidgetsBindingObserver {
  EarlyLinks() {
    WidgetsBinding.instance.addObserver(this);
  }

  Uri? _link;

  @override
  Future<bool> didPushRouteInformation(
    RouteInformation routeInformation,
  ) async {
    _link = routeInformation.uri;
    return true;
  }

  void handOverTo(GoRouter router) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.removeObserver(this);
      final link = _link;
      if (link == null) return;
      router.go(
        Uri(
          path: link.path,
          query: link.hasQuery ? link.query : null,
        ).toString(),
      );
    });
  }
}
