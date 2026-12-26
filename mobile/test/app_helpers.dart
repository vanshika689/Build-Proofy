import 'package:build_proof/app/app.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

UncontrolledProviderScope appWith(ProviderContainer container) =>
    UncontrolledProviderScope(
      container: container,
      child: const BuildProofApp(),
    );
