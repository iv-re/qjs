import 'dart:ffi';
import 'dart:isolate';

import 'package:qjs/qjs.dart';
import 'package:test/test.dart';

// How deep a plain JS recursion gets before QuickJS throws a RangeError.
const _maxDepthScript = '''
(() => {
  let n = 0;
  function f() { n++; f(); }
  try { f(); } catch (e) { return e instanceof RangeError ? n : -1; }
  return -2;
})()
''';

int _maxDepth(JSRuntime rt) =>
    rt.evaluateJavascript(_maxDepthScript).asNumber.toInt();

void main() {
  group('stack limit', () {
    const config = JSRuntimeConfig(maxStackSize: 256 * 1024);

    test('is measured from where a runtime is used, not created', () {
      final outer = JSRuntime.create(
        const JSRuntimeConfig(maxStackSize: 512 * 1024),
      );
      final reference = JSRuntime.create(config);
      JSRuntime? createdDeep;
      try {
        // Creates a runtime while `outer` is deep in a recursion, so QuickJS
        // records a stack top far below the one of a later call from Dart.
        outer.global['createRuntime'] = JSFunction.createFromHostFunction(
          outer,
          (rt, thisValue, args) {
            createdDeep = JSRuntime.create(config);
            return JSValue.undefined(rt);
          },
        ).asValue;
        outer.evaluateJavascript('''
          function down(k) { return k === 0 ? createRuntime() : down(k - 1); }
          down(${_maxDepth(outer) ~/ 2});
        ''');

        final expected = _maxDepth(reference);
        expect(expected, greaterThan(0));
        expect(_maxDepth(createdDeep!), closeTo(expected, expected * 0.05));
      } finally {
        createdDeep?.release();
        reference.release();
        outer.release();
      }
    });

    test('of a call from a host function counts the stack already used', () {
      final outer = JSRuntime.create(config);
      final inner = JSRuntime.create(
        const JSRuntimeConfig(maxStackSize: 512 * 1024),
      );
      try {
        final topLevel = _maxDepth(inner);
        var nested = 0;
        outer.global['measureInner'] = JSFunction.createFromHostFunction(
          outer,
          (rt, thisValue, args) {
            nested = _maxDepth(inner);
            return JSValue.undefined(rt);
          },
        ).asValue;
        outer.evaluateJavascript('''
          function down(k) { return k === 0 ? measureInner() : down(k - 1); }
          down(${_maxDepth(outer) ~/ 2});
        ''');

        expect(nested, greaterThan(0));
        expect(nested, lessThan(topLevel * 0.75));
      } finally {
        inner.release();
        outer.release();
      }
    });

    test('defaults to a size that throws instead of crashing', () {
      final rt = JSRuntime.create(const JSRuntimeConfig());
      final reference = JSRuntime.create(
        const JSRuntimeConfig(maxStackSize: 512 * 1024),
      );
      try {
        final expected = _maxDepth(reference);
        expect(_maxDepth(rt), closeTo(expected, expected * 0.05));
      } finally {
        reference.release();
        rt.release();
      }
    });

    test('holds when the isolate runs on other threads', () async {
      final rt = JSRuntime.create(config);
      try {
        final expected = _maxDepth(rt);
        final address = rt.ptr.address;
        for (var i = 0; i < 20; i++) {
          final (value, depth) = await Isolate.run(() {
            final shared = JSRuntime(Pointer.fromAddress(address));
            return (
              shared.evaluateJavascript('42').asNumber,
              _maxDepth(shared),
            );
          });
          expect(value, 42);
          expect(depth, closeTo(expected, expected * 0.05));
        }
      } finally {
        rt.release();
      }
    });
  });
}
