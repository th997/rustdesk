import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends Fake implements RustdeskImpl {
  @override
  bool isCustomClient({dynamic hint}) => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    platformFFI.setBindingForTesting(_Binding());
  });

  test('check-update defaults to disabled and round-trips via bool2option', () {
    expect(option2bool(kOptionEnableCheckUpdate, ''), isFalse);
    expect(option2bool(kOptionEnableCheckUpdate, 'N'), isFalse);
    expect(option2bool(kOptionEnableCheckUpdate, 'Y'), isTrue);

    expect(bool2option(kOptionEnableCheckUpdate, true), 'Y');
    expect(
      option2bool(
          kOptionEnableCheckUpdate, bool2option(kOptionEnableCheckUpdate, false)),
      isFalse,
    );

    expect(option2bool(kOptionEnableAudio, ''), isTrue);
  });
}
