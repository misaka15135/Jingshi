import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'studio.dart';
import 'ui/home.dart';
import 'ui/transcript.dart';
import 'ui/shared.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const JingshiApp());
}

class JingshiApp extends StatefulWidget {
  final Studio? studio;
  final String? family;
  const JingshiApp({super.key, this.studio, this.family});
  @override
  State<JingshiApp> createState() => _JingshiAppState();
}

class _JingshiAppState extends State<JingshiApp> {
  final _snack = GlobalKey<ScaffoldMessengerState>();
  late Future<Studio> pending;
  Studio? studio;
  @override
  void initState() {
    super.initState();
    pending = init();
  }

  Future<Studio> init() async {
    final loaded = widget.studio ?? await Studio.boot();
    if (mounted) {
      studio = loaded;
      loaded.addListener(_messages);
    }
    return loaded;
  }

  void _messages() {
    final s = studio;
    if (s == null || s.message.isEmpty) return;
    final text = s.message;
    s.message = '';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _snack.currentState
        ?..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(text), showCloseIcon: true));
    });
  }

  @override
  void dispose() {
    studio?.removeListener(_messages);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '精拾',
    debugShowCheckedModeBanner: false,
    theme: sheetTheme(family: widget.family),
    scaffoldMessengerKey: _snack,
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: FutureBuilder<Studio>(
      future: pending,
      builder: (context, state) {
        if (state.hasData) return Workbench(state.data!);
        return Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Brand(size: 65),
                  h14,
                  const Text('精拾', style: heading),
                  h20,
                  if (state.hasError) ...[
                    Text(
                      '本地资料库无法打开\n${explain(state.error!)}',
                      textAlign: TextAlign.center,
                    ),
                    h14,
                    FilledButton(
                      onPressed: () => setState(() {
                        pending = init();
                      }),
                      child: const Text('重试'),
                    ),
                  ] else
                    const SizedBox(
                      width: 120,
                      child: LinearProgressIndicator(),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

class Workbench extends StatefulWidget {
  final Studio s;
  const Workbench(this.s, {super.key});
  @override
  State<Workbench> createState() => _WorkbenchState();
}

class _WorkbenchState extends State<Workbench> {
  late final home = Home(widget.s);
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.s,
    child: home,
    builder: (context, child) {
      final s = widget.s;
      final m = s.opened;
      if (m != null) return Transcript(s, m, key: ValueKey(m.id));
      return PopScope(
        canPop: !s.preparing,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && s.preparing) unawaited(s.cancel());
        },
        child: Stack(
          children: [
            child!,
            if (s.preparing) ...[
              const ModalBarrier(dismissible: false, color: Color(0x660b2334)),
              Center(
                child: Card(
                  color: Colors.white,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(30, 28, 30, 14),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Brand(size: 48),
                        h20,
                        Text(s.stage, style: titleStyle),
                        h14,
                        const SizedBox(
                          width: 186,
                          child: LinearProgressIndicator(),
                        ),
                        h14,
                        TextButton(
                          onPressed: s.cancelling ? null : s.cancel,
                          child: const Text('取消'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      );
    },
  );
}
