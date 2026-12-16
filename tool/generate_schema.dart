// Bootstrap the native source before compiling it for JNIgen.
// Run `dart run pigeon --input pigeons/api.dart` for the full generation.
import 'dart:io';
import 'package:pigeon/pigeon.dart';

Future<void> main() async {
  exitCode = await Pigeon.runWithOptions(
    const PigeonOptions(input: 'pigeons/api.dart'),
    // Pigeon exposes schema-only generation through its bootstrap/test option.
    // ignore: invalid_use_of_visible_for_testing_member
    skipJnigen: true,
  );
}
