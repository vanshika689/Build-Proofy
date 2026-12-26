sealed class ServerStatus {
  const ServerStatus();
}

class Connecting extends ServerStatus {
  const Connecting();
}

// The server is taking longer than usual, most likely starting after idling
class Waking extends ServerStatus {
  const Waking(this.elapsed);

  final Duration elapsed;
}

class Ready extends ServerStatus {
  const Ready(this.info);

  final ServerInfo info;
}

class UpdateRequired extends ServerStatus {
  const UpdateRequired(this.info);

  final ServerInfo info;
}

enum ConnectionProblem {
  noInternet,
  noResponse,
  insecureConnection,
  rateLimited,
  serviceUnavailable,
}

class Disconnected extends ServerStatus {
  const Disconnected(this.problem);

  final ConnectionProblem problem;
}

class ServerInfo {
  const ServerInfo({required this.version, required this.minimumAppBuild});

  factory ServerInfo.fromJson(Map<String, dynamic> json) => ServerInfo(
    version: json['version'] as String,
    minimumAppBuild: json['minimumAppBuild'] as int,
  );

  final String version;
  final int minimumAppBuild;
}
