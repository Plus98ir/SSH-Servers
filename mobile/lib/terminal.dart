import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:xterm/xterm.dart';

import 'l10n.dart';
import 'main.dart';
import 'ssh.dart';
import 'store.dart';
import 'sync.dart';

class TerminalScreen extends StatefulWidget {
  final Sess sess;
  final bool fresh;
  const TerminalScreen({super.key, required this.sess, this.fresh = false});
  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends State<TerminalScreen> implements SessUI {
  Sess get s => widget.sess;
  final _focus = FocusNode();
  final _tc = TerminalController();
  final _otherTc = TerminalController();
  final _otherFocus = FocusNode(canRequestFocus: false);
  Offset _pan = Offset.zero;
  bool _gesture = false;
  DateTime _lastTap = DateTime(0);
  Offset _downAt = Offset.zero, _lastTapAt = Offset.zero;

  /// two-finger pinch = text size (raw pointers, saved when the fingers lift)
  final _ptrs = <int, Offset>{};
  bool _pinched = false;
  double _pinchDist = 0, _pinchFont = 13;
  double? _liveFont;
  double get _font => _liveFont ?? AppState.I.fontSize;
  double _spread() {
    final v = _ptrs.values.toList();
    return (v[0] - v[1]).distance;
  }

  /// double tap anywhere on the terminal = Tab (raw pointer events, so the terminal's own gestures keep working)
  void _pointerDown(PointerDownEvent e) {
    _ptrs[e.pointer] = e.position;
    if (_ptrs.length == 1) {
      _downAt = e.position;
      _pinched = false;
    } else if (_ptrs.length == 2) {
      _pinched = true;
      _pinchDist = _spread();
      _pinchFont = _font;
      _tc.clearSelection();
    }
  }

  void _pointerMove(PointerMoveEvent e) {
    if (!_ptrs.containsKey(e.pointer)) return;
    _ptrs[e.pointer] = e.position;
    if (_ptrs.length != 2 || _pinchDist < 20) return;
    final f = ((_pinchFont * _spread() / _pinchDist) * 2).round().clamp(16, 56) / 2; // 8..28, half steps
    if (f != _font) setState(() => _liveFont = f);
  }

  void _pointerEnd(PointerEvent e) {
    _ptrs.remove(e.pointer);
    if (_ptrs.isEmpty && _liveFont != null) {
      AppState.I.setFont(_liveFont!);
      _liveFont = null;
    }
  }

  void _pointerUp(PointerUpEvent e) {
    final was = _ptrs.length;
    _pointerEnd(e);
    if (_pinched || was > 1) return;
    // copy on select: the long-press selection is final once the finger lifts
    if (AppState.I.copySel && _tc.selection != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tc.selection != null) _copySel();
      });
      return;
    }
    if ((e.position - _downAt).distance > 18) return; // a drag, not a tap
    final now = DateTime.now();
    if (now.difference(_lastTap).inMilliseconds < 320 && (e.position - _lastTapAt).distance < 40) {
      _tc.clearSelection();
      s.term.keyInput(TerminalKey.tab);
      HapticFeedback.selectionClick();
      _lastTap = DateTime(0);
    } else {
      _lastTap = now;
      _lastTapAt = e.position;
    }
  }

  /// gesture mode: left/right moves the cursor between characters, up/down walks the command history.
  /// Each swipe sticks to the axis it started on; steps are wide so it never races.
  int _axis = 0; // 0 undecided, 1 horizontal, 2 vertical
  void _onPan(DragUpdateDetails d) {
    _pan += d.delta;
    if (_axis == 0) {
      if (_pan.distance < 14) return;
      _axis = _pan.dx.abs() >= _pan.dy.abs() ? 1 : 2;
      _pan = Offset.zero;
      return;
    }
    const stepX = 36.0, stepY = 60.0;
    if (_axis == 1) {
      while (_pan.dx.abs() >= stepX) {
        s.term.keyInput(_pan.dx > 0 ? TerminalKey.arrowRight : TerminalKey.arrowLeft);
        _pan = Offset(_pan.dx - stepX * _pan.dx.sign, 0);
        HapticFeedback.selectionClick();
      }
    } else {
      while (_pan.dy.abs() >= stepY) {
        s.term.keyInput(_pan.dy > 0 ? TerminalKey.arrowDown : TerminalKey.arrowUp);
        _pan = Offset(0, _pan.dy - stepY * _pan.dy.sign);
        HapticFeedback.selectionClick();
      }
    }
  }

  @override
  void initState() {
    super.initState();
    s.addListener(_re);
    s.ctrl.addListener(_re);
    Sess.changes.addListener(_re);
    _tc.addListener(_re); // selection on/off → Copy button
    s.term.onPrivateOSC = _osc;
    if (AppState.I.keepAwake) WakelockPlus.enable();
    if (widget.fresh) WidgetsBinding.instance.addPostFrameCallback((_) => _connect());
  }

  @override
  void dispose() {
    s.removeListener(_re);
    s.ctrl.removeListener(_re);
    _tc.removeListener(_re);
    Sess.changes.removeListener(_re);
    _otherFocus.dispose();
    WakelockPlus.disable();
    _focus.dispose();
    super.dispose();
  }

  void _re() {
    if (mounted) setState(() {});
  }

  Server get server => s.server;

  /// OSC 52: a program on the server (Claude Code /copy, tmux, vim, mc…) puts text on the phone's clipboard
  void _osc(String code, List<String> args) {
    if (code != '52' || args.length < 2 || args.last == '?') return;
    try {
      final txt = utf8.decode(base64.decode(args.last.replaceAll(RegExp(r'\s'), '')), allowMalformed: true);
      if (txt.isEmpty) return;
      Clipboard.setData(ClipboardData(text: txt));
      toast(t('copied'));
    } catch (_) {}
  }

  /// copy the selected text (long press, then drag to grow it); trailing blanks of each line dropped
  void _copySel() {
    final sel = _tc.selection;
    if (sel == null) return;
    final txt = s.term.buffer.getText(sel).split('\n').map((l) => l.trimRight()).join('\n').trimRight();
    _tc.clearSelection();
    if (txt.isEmpty) return;
    Clipboard.setData(ClipboardData(text: txt));
    HapticFeedback.selectionClick();
    toast(t('copied'));
  }

  Future<void> _connect({String? password, bool askedPassword = false, bool install = false, bool remember = false}) async {
    s.term.write('\x1b[90m${t('connecting')} ${server.addr}\x1b[0m\r\n');
    try {
      await s.connect(this, password: password);
      _focus.requestFocus();
      if (askedPassword && password != null) {
        if (remember) await AppState.I.savePassword(server.id, password);
        if (install) {
          try {
            await s.installKey();
            toast(t('keyInstalled'));
          } catch (e) {
            toast(t('keyFail', e), err: true);
          }
        }
      }
    } on AuthNeeded {
      if (askedPassword) toast(t('authFail'), err: true);
      AppState.I.setKeyOK(server.id, false);
      final r = await _askPassword();
      if (r == null) {
        s.close();
        if (mounted) Navigator.pop(context);
        return;
      }
      await _connect(password: r.$1, askedPassword: true, install: r.$2, remember: r.$3);
    } on HostKeyRejected {
      s.close();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      s.state = SessState.closed;
      s.error = '$e';
      s.term.write('\r\n\x1b[31m${t('connFail', e)}\x1b[0m\r\n');
      _re();
    }
  }

  @override
  Future<bool> confirmHostKey(Server sv, String fp, bool first) async {
    if (!mounted) return false;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (d) => AlertDialog(
        title: Text(first ? t('hkNewT') : t('hkChgT'), style: TextStyle(color: first ? cText : cWarn)),
        content: Text(first ? t('hkNew', fp) : t('hkChg', fp), style: const TextStyle(height: 1.7)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: Text(t('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(t('accept'))),
        ],
      ),
    );
    return ok == true;
  }

  /// (password, installKey, remember)
  Future<(String, bool, bool)?> _askPassword() async {
    if (!mounted) return null;
    final pw = TextEditingController();
    var install = true, remember = false, hide = true;
    return showDialog<(String, bool, bool)>(
      context: context,
      barrierDismissible: false,
      builder: (d) => StatefulBuilder(
        builder: (d, setS) => AlertDialog(
          title: Text(t('passFor', server.addr), style: const TextStyle(fontSize: 16)),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: pw,
              autofocus: true,
              obscureText: hide,
              textDirection: TextDirection.ltr,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                suffixIcon: IconButton(icon: Icon(hide ? Icons.visibility_outlined : Icons.visibility_off_outlined), onPressed: () => setS(() => hide = !hide)),
              ),
              onSubmitted: (_) => Navigator.pop(d, (pw.text, install, remember)),
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              value: install,
              onChanged: (v) => setS(() => install = v ?? false),
              title: Text(t('installKey'), style: const TextStyle(fontSize: 13.5)),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
            ),
            CheckboxListTile(
              value: remember,
              onChanged: (v) => setS(() => remember = v ?? false),
              title: Text(t('remember'), style: const TextStyle(fontSize: 13.5)),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: Text(t('cancel'))),
            FilledButton(onPressed: () => Navigator.pop(d, (pw.text, install, remember)), child: Text(t('login'))),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- sessions (+ and grid)

  void _openSession(Sess other, {bool fresh = false}) {
    Navigator.pushReplacement(
        context,
        PageRouteBuilder(
          pageBuilder: (_, __, ___) => TerminalScreen(sess: other, fresh: fresh),
          transitionDuration: Duration.zero,
        ));
  }

  void _newSession() {
    final list = AppState.I.doc.servers;
    showModalBottomSheet(
      context: context,
      builder: (c) => SafeArea(
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(12, 0, 12, 12), children: [
          for (final sv in list)
            ListTile(
              leading: CircleAvatar(
                  radius: 16,
                  backgroundColor: hexColor(sv.color),
                  child: Text(sv.name.isEmpty ? '?' : sv.name.characters.first.toUpperCase(),
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700))),
              title: Text(sv.name),
              subtitle: Text(sv.addr, textDirection: TextDirection.ltr, style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: cMuted)),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              onTap: () {
                Navigator.pop(c);
                final n = Sess(sv);
                Sess.open.add(n);
                Sess.changes.value++;
                _openSession(n, fresh: true);
              },
            ),
        ]),
      ),
    );
  }

  void _sessions() {
    showModalBottomSheet(
      context: context,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(t('sessions'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 2.4,
              children: [
                for (final o in Sess.open)
                  Material(
                    color: identical(o, s) ? cAccent.withValues(alpha: .15) : cCard,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: identical(o, s) ? cAccent : cLine)),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () {
                        Navigator.pop(c);
                        if (!identical(o, s)) _openSession(o);
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Row(children: [
                          Icon(Icons.circle, size: 9, color: o.state == SessState.connected ? cOk : (o.state == SessState.closed ? cDanger : cWarn)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(o.server.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                              Text(o.server.host,
                                  maxLines: 1,
                                  textDirection: TextDirection.ltr,
                                  style: const TextStyle(fontSize: 11, color: cMuted, fontFamily: 'JetBrainsMono')),
                            ]),
                          ),
                        ]),
                      ),
                    ),
                  ),
              ],
            ),
          ]),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0B0E13),
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        child: Column(children: [
          Expanded(child: _panes()),
          _bar(),
          _keys(),
        ]),
      ),
    );
  }

  /// wide screen (landscape / tablet) + more than one session: two terminals side by side
  bool get _wide => MediaQuery.sizeOf(context).width >= 640;
  Sess? get _other {
    final open = Sess.open;
    final i = open.indexOf(s);
    if (!AppState.I.split || !_wide || open.length < 2 || i < 0) return null;
    return open[(i + 1) % open.length];
  }

  Widget _panes() {
    final o = _other;
    if (o == null) return _pane();
    final first = Sess.open.indexOf(s) < Sess.open.indexOf(o); // keep the list order, so panes don't jump when switching
    final mine = _framed(_pane(), on: true, name: server.name, color: server.color);
    final theirs = _framed(
      Stack(children: [
        Positioned.fill(
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: TerminalView(
              o.term,
              controller: _otherTc,
              focusNode: _otherFocus,
              readOnly: true,
              backgroundOpacity: 0,
              padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
              textStyle: _style,
              theme: _theme,
            ),
          ),
        ),
        Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => _openSession(o))),
      ]),
      on: false,
      name: o.server.name,
      color: o.server.color,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Row(children: [
          Expanded(child: first ? mine : theirs),
          const SizedBox(width: 6),
          Expanded(child: first ? theirs : mine),
        ]),
      ),
    );
  }

  Widget _framed(Widget child, {required bool on, required String name, required String color}) => Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: on ? cAccent.withValues(alpha: .6) : cLine),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          Container(
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            color: const Color(0x08FFFFFF),
            child: Row(children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: hexColor(color), shape: BoxShape.circle)),
              const SizedBox(width: 8),
              Expanded(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: on ? cText : cMuted))),
            ]),
          ),
          Expanded(child: child),
        ]),
      );

  TerminalStyle get _style => TerminalStyle(fontSize: _font, fontFamily: 'JetBrainsMono', height: 1.2);

  Widget _pane() {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Listener(
        onPointerDown: _pointerDown,
        onPointerMove: _pointerMove,
        onPointerUp: _pointerUp,
        onPointerCancel: _pointerEnd,
        child: Stack(children: [
          Positioned.fill(
            child: TerminalView(
              s.term,
              controller: _tc,
              focusNode: _focus,
              autofocus: true,
              // no suggestions / composing: one Enter press is enough on Samsung & Gboard
              keyboardType: TextInputType.visiblePassword,
              backgroundOpacity: 0,
              padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
              textStyle: _style,
              theme: _theme,
            ),
          ),
          if (_gesture)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) {
                  _pan = Offset.zero;
                  _axis = 0;
                },
                onPanUpdate: _onPan,
                onTap: () => _focus.requestFocus(),
              ),
            ),
          if (_tc.selection != null && !_gesture && !AppState.I.copySel)
            Positioned(
              top: 8,
              left: 0,
              right: 0,
              child: Center(
                child: Material(
                  color: cAccent,
                  borderRadius: BorderRadius.circular(20),
                  elevation: 4,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: _copySel,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        const Icon(Icons.copy_rounded, size: 18, color: Color(0xFF0B0E13)),
                        const SizedBox(width: 8),
                        Text(t('copy'), style: const TextStyle(fontSize: 14, color: Color(0xFF0B0E13), fontWeight: FontWeight.w700, fontFamily: 'Vazirmatn')),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
          if (_gesture)
            Positioned(
              top: 8,
              right: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                    color: cAccent.withValues(alpha: .18), borderRadius: BorderRadius.circular(10), border: Border.all(color: cAccent.withValues(alpha: .5))),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.swipe_rounded, size: 16, color: cAccent),
                  const SizedBox(width: 6),
                  Text(t('gestureOn'), style: const TextStyle(fontSize: 12, color: cAccent, fontFamily: 'Vazirmatn')),
                ]),
              ),
            ),
        ]),
      ),
    );
  }

  // same colors as the Windows app's terminal
  static const _theme = TerminalTheme(
    cursor: Color(0xFF22C38E),
    selection: Color(0x4D22C38E),
    foreground: Color(0xFFD8DEE9),
    background: Color(0xFF0B0E13),
    black: Color(0xFF1C212B),
    red: Color(0xFFFF6B7A),
    green: Color(0xFF3DDC97),
    yellow: Color(0xFFF5C46B),
    blue: Color(0xFF5AA9FF),
    magenta: Color(0xFFC792EA),
    cyan: Color(0xFF4FD1C5),
    white: Color(0xFFD8DEE9),
    brightBlack: Color(0xFF5F6878),
    brightRed: Color(0xFFFF8B98),
    brightGreen: Color(0xFF6FF0B5),
    brightYellow: Color(0xFFFFDC8A),
    brightBlue: Color(0xFF82C0FF),
    brightMagenta: Color(0xFFDDB3FF),
    brightCyan: Color(0xFF7FE7DC),
    brightWhite: Color(0xFFFFFFFF),
    searchHitBackground: Color(0xFFFFC857),
    searchHitBackgroundCurrent: Color(0xFFFF9F1C),
    searchHitForeground: Color(0xFF000000),
  );

  Widget _round(Widget child, VoidCallback onTap, {double w = 46}) => Material(
        color: const Color(0xFF22262E),
        borderRadius: BorderRadius.circular(16),
        child: InkWell(borderRadius: BorderRadius.circular(16), onTap: onTap, child: SizedBox(width: w, height: 46, child: Center(child: child))),
      );

  Widget _bar() {
    final st = s.state;
    final dot = st == SessState.connected ? cOk : (st == SessState.closed ? cDanger : cWarn);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
        child: Row(children: [
          _round(const Icon(Icons.chevron_left_rounded, size: 28, color: cText), () => Navigator.pop(context)),
          const SizedBox(width: 10),
          Expanded(
            child: Material(
              color: const Color(0xFF22262E),
              borderRadius: BorderRadius.circular(16),
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: st == SessState.closed ? () => _connect() : null,
                child: SizedBox(
                  height: 46,
                  child: Row(children: [
                    const SizedBox(width: 12),
                    st == SessState.connecting
                        ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: cWarn))
                        : Icon(st == SessState.closed ? Icons.refresh_rounded : Icons.circle, size: st == SessState.closed ? 18 : 10, color: dot),
                    const SizedBox(width: 10),
                    Container(width: 10, height: 10, decoration: BoxDecoration(color: hexColor(server.color), borderRadius: BorderRadius.circular(3))),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(st == SessState.closed ? t('reconnect') : server.name,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, color: cText, fontWeight: FontWeight.w500)),
                    ),
                    IconButton(
                      tooltip: t('disconnect'),
                      icon: const Icon(Icons.close_rounded, color: cMuted),
                      onPressed: () {
                        s.close();
                        Navigator.pop(context);
                      },
                    ),
                  ]),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          _round(const Icon(Icons.add_rounded, size: 26, color: cText), _newSession),
          if (_wide && Sess.open.length > 1) ...[
            const SizedBox(width: 10),
            _round(
              Icon(Icons.vertical_split_rounded, size: 22, color: AppState.I.split ? cAccent : cText),
              () {
                AppState.I.setSplit(!AppState.I.split);
                toast(AppState.I.split ? t('splitOn') : t('splitOff'));
                _re();
              },
            ),
          ],
          const SizedBox(width: 10),
          _round(const Icon(Icons.grid_view_rounded, size: 22, color: cText), _sessions),
        ]),
      ),
    );
  }

  Widget _keys() {
    Widget k(Widget child, VoidCallback onTap, {bool on = false}) => InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 13),
            alignment: Alignment.center,
            decoration: on ? BoxDecoration(color: cAccent.withValues(alpha: .22), borderRadius: BorderRadius.circular(10)) : null,
            child: child,
          ),
        );
    Widget txt(String s, {Color c = cText}) => Text(s, style: TextStyle(fontSize: 17, color: c, fontWeight: FontWeight.w500));
    Widget ic(IconData i) => Icon(i, size: 24, color: cText);
    void key(TerminalKey key) => s.term.keyInput(key);

    // gesture mode toggle: while on, swiping over the terminal sends arrow keys
    final pad = k(Icon(Icons.open_with_rounded, size: 24, color: _gesture ? cAccent : cText), () => setState(() => _gesture = !_gesture), on: _gesture);

    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
        height: 50,
        color: const Color(0xFF16181D),
        child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 4), children: [
          k(txt('^C'), () => s.send('\x03')),
          k(txt('^X'), () => s.send('\x18')),
          k(ic(Icons.keyboard_return_rounded), () => s.send('\r')),
          pad,
          k(ic(Icons.arrow_back_rounded), () => key(TerminalKey.arrowLeft)),
          k(ic(Icons.arrow_forward_rounded), () => key(TerminalKey.arrowRight)),
          k(ic(Icons.arrow_upward_rounded), () => key(TerminalKey.arrowUp)),
          k(ic(Icons.arrow_downward_rounded), () => key(TerminalKey.arrowDown)),
          k(txt('tab'), () => key(TerminalKey.tab)),
          k(txt('esc'), () => key(TerminalKey.escape)),
          k(txt('ctrl', c: s.ctrl.value ? cAccent : cText), () => s.ctrl.value = !s.ctrl.value, on: s.ctrl.value),
          k(txt('paste'), () async {
            final d = await Clipboard.getData('text/plain');
            if (d?.text != null) s.send(d!.text!);
          }),
          k(txt('/'), () => s.send('/')),
          k(txt('|'), () => s.send('|')),
          k(txt('-'), () => s.send('-')),
          k(txt('~'), () => s.send('~')),
        ]),
      ),
    );
  }
}
