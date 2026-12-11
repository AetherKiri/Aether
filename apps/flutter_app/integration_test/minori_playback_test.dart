import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'minori_playback_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;
  testWidgets(
    'Minori imports, reveals dialogue, follows a choice and reloads a save',
    exerciseMinoriPlayback,
    skip: !const bool.fromEnvironment('AETHER_EXPECT_MINORI'),
  );
}
