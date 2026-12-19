import 'dart:async';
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

// ---------------------------------------------------------------- customizable extra keys catalog

class _KeySpec {
  final String id;
  final String label;
  final String descFa;
  final String descEn;
  final Color? color;
  final bool repeatable;
  const _KeySpec(this.id, this.label, this.descFa, this.descEn, {this.color, this.repeatable = false});
}

const _allKeySpecs = <_KeySpec>[
  _KeySpec('esc', 'ESC', 'خروج / لغو حالت', 'Escape', color: Color(0xFFFCD34D)),
  _KeySpec('tab', 'TAB', 'تکمیل خودکار دستور', 'Autocomplete / Tab'),
  _KeySpec('ctrl', 'CTRL', 'کلید چسبنده Ctrl', 'Sticky Ctrl modifier'),
  _KeySpec('alt', 'ALT', 'کلید چسبنده Alt / Meta', 'Sticky Alt modifier', color: Color(0xFF7DD3FC)),
  _KeySpec('ctrlc', '^C', 'توقف دستور (SIGINT)', 'Interrupt process', color: Color(0xFFFB7185)),
  _KeySpec('left', '←', 'جهت چپ (نگه‌دار برای تکرار)', 'Arrow left (hold to repeat)', repeatable: true),
  _KeySpec('up', '↑', 'دستور قبلی (نگه‌دار برای تکرار)', 'History up (hold to repeat)', repeatable: true),
  _KeySpec('down', '↓', 'دستور بعدی (نگه‌دار برای تکرار)', 'History down (hold to repeat)', repeatable: true),
  _KeySpec('right', '→', 'جهت راست (نگه‌دار برای تکرار)', 'Arrow right (hold to repeat)', repeatable: true),
  _KeySpec('enter', '↵', 'اجرا / Enter', 'Return / Enter'),
  _KeySpec('paste', 'Paste', 'پیست از کلیپ‌بورد', 'Paste clipboard', color: Color(0xFF34D399)),
  _KeySpec('ctrld', '^D', 'خروج از شل (EOF)', 'End of file / exit', color: Color(0xFFFDA4AF)),
  _KeySpec('ctrlz', '^Z', 'توقف موقت برنامه', 'Suspend process'),
  _KeySpec('ctrll', '^L', 'پاک کردن صفحه', 'Clear screen'),
  _KeySpec('ctrlx', '^X', 'خروج از nano', 'Nano exit'),
  _KeySpec('ctrlo', '^O', 'ذخیره در nano', 'Nano save'),
  _KeySpec('ctrla', '^A', 'رفتن به اول خط', 'Jump to line start'),
  _KeySpec('ctrle', '^E', 'رفتن به آخر خط', 'Jump to line end'),
  _KeySpec('ctrlr', '^R', 'جستجو در تاریخچه', 'Reverse history search'),
  _KeySpec('ctrlu', '^U', 'پاک کردن کل خط', 'Clear line before cursor'),
  _KeySpec('ctrlw', '^W', 'حذف کلمه قبلی', 'Delete previous word'),
  _KeySpec('home', 'HOME', 'ابتدای خط', 'Home key'),
  _KeySpec('end', 'END', 'انتهای خط', 'End key'),
  _KeySpec('pgup', 'PGUP', 'صفحه قبل', 'Page Up', repeatable: true),
  _KeySpec('pgdn', 'PGDN', 'صفحه بعد', 'Page Down', repeatable: true),
  _KeySpec('bksp', '⌫', 'پاک کردن کاراکتر قبلی', 'Backspace', repeatable: true),
  _KeySpec('del', 'DEL', 'حذف کاراکتر بعدی', 'Forward delete', repeatable: true),
  _KeySpec('slash', '/', 'اسلش مسیر', 'Path slash /'),
  _KeySpec('pipe', '|', 'پایپ خروجی', 'Pipe |'),
  _KeySpec('dash', '-', 'خط تیره فلگ‌ها', 'Flag dash -'),
  _KeySpec('tilde', '~', 'پوشه Home', 'Home directory ~'),
  _KeySpec('f1', 'F1', 'کلید F1', 'Function F1'),
  _KeySpec('f2', 'F2', 'کلید F2', 'Function F2'),
  _KeySpec('f10', 'F10', 'خروج از htop / mc', 'Quit htop / mc (F10)'),
];

final _keySpecById = {for (final k in _allKeySpecs) k.id: k};

const _symbolChars = <String>['/', '|', '-', '~', '_', '"', "'", r'$', '&', '*', '=', ':', '.', '>', '<', '{', '}', '[', ']'];

// ---------------------------------------------------------------- screen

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
  bool _showPadToast = false;
  Timer? _padToastTimer;
  bool _selectMode = false;
  String _selectBuf = '';
  bool _closing = false;
  String _dockMode = 'keys'; // keys | snip | sym
  bool _snipPopup = false;
  DateTime _lastTap = DateTime(0);
  Offset _downAt = Offset.zero, _lastTapAt = Offset.zero;

  Timer? _repeatTimer;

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
      setState(() => _liveFont = null);
    }
  }

  void _pointerUp(PointerUpEvent e) {
    final was = _ptrs.length;
    _pointerEnd(e);
    if (_pinched || was > 1) return;
    if (_tc.selection != null) {
      final moved = (e.position - _downAt).distance;
      // Stationary long-press on a word -> open standard native Android selection handles in-place
      if (moved < 18) {
        _tc.clearSelection();
        _enterSelectMode();
        return;
      }
      if (AppState.I.copySel) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _tc.selection != null) _copySel();
        });
      }
      return;
    }
    if ((e.position - _downAt).distance > 18) return;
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

  /// trackpad / gesture mode: left/right moves cursor, up/down walks command history.
  int _axis = 0; // 0 undecided, 1 horizontal, 2 vertical
  void _onPan(DragUpdateDetails d) {
    _pan += d.delta;
    if (_axis == 0) {
      if (_pan.distance < 14) return;
      _axis = _pan.dx.abs() >= _pan.dy.abs() ? 1 : 2;
      _pan = Offset.zero;
      return;
    }
    const stepX = 32.0, stepY = 52.0;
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
    s.alt.addListener(_re);
    Sess.changes.addListener(_re);
    AppState.I.addListener(_re);
    _tc.addListener(_re);
    s.term.onPrivateOSC = _osc;
    if (AppState.I.keepAwake) WakelockPlus.enable();
    if (widget.fresh) WidgetsBinding.instance.addPostFrameCallback((_) => _connect());
  }

  @override
  void dispose() {
    _stopRepeat();
    _padToastTimer?.cancel();
    s.removeListener(_re);
    s.ctrl.removeListener(_re);
    s.alt.removeListener(_re);
    _tc.removeListener(_re);
    Sess.changes.removeListener(_re);
    AppState.I.removeListener(_re);
    _otherFocus.dispose();
    WakelockPlus.disable();
    _focus.dispose();
    super.dispose();
  }

  void _re() {
    if (!mounted) return;
    if (s.exitedCleanly && !_closing) {
      _closing = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        s.close();
        Navigator.pop(context);
      });
      return;
    }
    setState(() {});
  }

  void _toggleTrackpad() {
    HapticFeedback.selectionClick();
    final next = !_gesture;
    _padToastTimer?.cancel();
    setState(() {
      _gesture = next;
      _showPadToast = next;
    });
    if (next) {
      _padToastTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _showPadToast = false);
      });
    }
  }

  void _enterSelectMode() {
    HapticFeedback.selectionClick();
    SystemChannels.textInput.invokeMethod('TextInput.hide');
    _focus.unfocus();
    setState(() {
      _gesture = false;
      _showPadToast = false;
      _snipPopup = false;
      _selectBuf = _bufferSnapshot();
      _selectMode = true;
    });
  }

  Server get server => s.server;

  /// Toggle Android's native system keyboard
  void _toggleKeyboard() {
    HapticFeedback.selectionClick();
    final kbOpen = MediaQuery.viewInsetsOf(context).bottom > 40;
    if (kbOpen) {
      SystemChannels.textInput.invokeMethod('TextInput.hide');
      _focus.unfocus();
    } else {
      if (_gesture) setState(() => _gesture = false);
      _focus.requestFocus();
      SystemChannels.textInput.invokeMethod('TextInput.show');
    }
  }

  /// OSC 52: a program on the server puts text on the phone's clipboard
  void _osc(String code, List<String> args) {
    if (code != '52' || args.length < 2 || args.last == '?') return;
    try {
      final txt = utf8.decode(base64.decode(args.last.replaceAll(RegExp(r'\s'), '')), allowMalformed: true);
      if (txt.isEmpty) return;
      Clipboard.setData(ClipboardData(text: txt));
      toast(t('copied'));
    } catch (_) {}
  }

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

  /// Extract recent buffer lines for native Android SelectableText sheet
  String _bufferSnapshot() {
    final buf = s.term.buffer;
    final total = buf.lines.length;
    final start = total > 200 ? total - 200 : 0;
    final out = <String>[];
    for (var i = start; i < total; i++) {
      out.add(buf.lines[i].getText().trimRight());
    }
    while (out.isNotEmpty && out.last.isEmpty) {
      out.removeLast();
    }
    return out.join('\n');
  }

  void _openSelectSheet() {
    if (_selectMode) {
      setState(() => _selectMode = false);
    } else {
      _enterSelectMode();
    }
  }

  // ---------------------------------------------------------------- key dispatch + hold-to-repeat

  void _stopRepeat() {
    _repeatTimer?.cancel();
    _repeatTimer = null;
  }

  void _startRepeat(String id) {
    _stopRepeat();
    _repeatTimer = Timer(const Duration(milliseconds: 360), () {
      _repeatTimer = Timer.periodic(const Duration(milliseconds: 65), (_) {
        _fireKey(id, haptic: false);
      });
    });
  }

  Future<void> _fireKey(String id, {bool haptic = true}) async {
    if (haptic) HapticFeedback.selectionClick();
    switch (id) {
      case 'esc':
        s.term.keyInput(TerminalKey.escape);
      case 'tab':
        s.term.keyInput(TerminalKey.tab);
      case 'ctrl':
        s.ctrl.value = !s.ctrl.value;
      case 'alt':
        s.alt.value = !s.alt.value;
      case 'ctrlc':
        s.send('\x03');
      case 'ctrld':
        s.send('\x04');
      case 'ctrlz':
        s.send('\x1a');
      case 'ctrll':
        s.send('\x0c');
      case 'ctrlx':
        s.send('\x18');
      case 'ctrlo':
        s.send('\x0f');
      case 'ctrla':
        s.send('\x01');
      case 'ctrle':
        s.send('\x05');
      case 'ctrlr':
        s.send('\x12');
      case 'ctrlu':
        s.send('\x15');
      case 'ctrlw':
        s.send('\x17');
      case 'left':
        s.term.keyInput(TerminalKey.arrowLeft);
      case 'up':
        s.term.keyInput(TerminalKey.arrowUp);
      case 'down':
        s.term.keyInput(TerminalKey.arrowDown);
      case 'right':
        s.term.keyInput(TerminalKey.arrowRight);
      case 'enter':
        s.send('\r');
      case 'paste':
        final d = await Clipboard.getData('text/plain');
        if (d?.text != null) s.send(d!.text!);
      case 'home':
        s.term.keyInput(TerminalKey.home);
      case 'end':
        s.term.keyInput(TerminalKey.end);
      case 'pgup':
        s.term.keyInput(TerminalKey.pageUp);
      case 'pgdn':
        s.term.keyInput(TerminalKey.pageDown);
      case 'bksp':
        s.term.keyInput(TerminalKey.backspace);
      case 'del':
        s.term.keyInput(TerminalKey.delete);
      case 'slash':
        s.send('/');
      case 'pipe':
        s.send('|');
      case 'dash':
        s.send('-');
      case 'tilde':
        s.send('~');
      case 'f1':
        s.term.keyInput(TerminalKey.f1);
      case 'f2':
        s.term.keyInput(TerminalKey.f2);
      case 'f10':
        s.term.keyInput(TerminalKey.f10);
    }
  }

  // ---------------------------------------------------------------- customize keys sheet

  void _openCustomizeKeys() {
    HapticFeedback.selectionClick();
    // Build ordered list: active keys first in user's order, then remaining keys from catalog
    var active = List<String>.from(AppState.I.termKeys.where(_keySpecById.containsKey));
    var inactive = _allKeySpecs.map((e) => e.id).where((id) => !active.contains(id)).toList();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF101520),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (c) => StatefulBuilder(
        builder: (c, setS) {
          final ordered = [...active, ...inactive];
          void save() => AppState.I.setTermKeys(active.isEmpty ? defaultTermKeys : active);
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.72,
            minChildSize: 0.45,
            maxChildSize: 0.92,
            builder: (c, sc) => SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Center(child: Container(width: 36, height: 4, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2)))),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(t('customKeys'), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: cText)),
                        Text(t('customKeysSub'), style: const TextStyle(fontSize: 11.5, color: cMuted)),
                      ]),
                    ),
                    TextButton(
                      onPressed: () {
                        setS(() {
                          active = List<String>.from(defaultTermKeys);
                          inactive = _allKeySpecs.map((e) => e.id).where((id) => !active.contains(id)).toList();
                        });
                        save();
                      },
                      child: Text(t('resetDefault')),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView.separated(
                      controller: sc,
                      itemCount: ordered.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 6),
                      itemBuilder: (c, idx) {
                        final id = ordered[idx];
                        final spec = _keySpecById[id]!;
                        final isOn = idx < active.length;
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: isOn ? const Color(0xFF161D2B) : const Color(0xFF0C1018),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: isOn ? Colors.white12 : Colors.white.withValues(alpha: 0.05)),
                          ),
                          child: Row(children: [
                            Checkbox(
                              value: isOn,
                              activeColor: const Color(0xFF38BDF8),
                              visualDensity: VisualDensity.compact,
                              onChanged: (v) {
                                setS(() {
                                  if (v == true) {
                                    inactive.remove(id);
                                    active.add(id);
                                  } else {
                                    active.remove(id);
                                    inactive.insert(0, id);
                                  }
                                });
                                save();
                              },
                            ),
                            Container(
                              constraints: const BoxConstraints(minWidth: 46),
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: const Color(0xFF1E2534),
                                borderRadius: BorderRadius.circular(7),
                                border: Border.all(color: Colors.white12),
                              ),
                              child: Text(spec.label,
                                  style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, fontWeight: FontWeight.w600, color: spec.color ?? cText)),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(lang == 'en' ? spec.descEn : spec.descFa,
                                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: cMuted)),
                            ),
                            if (isOn) ...[
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                icon: Icon(Icons.keyboard_arrow_up_rounded, size: 20, color: idx > 0 ? cText : Colors.white24),
                                onPressed: idx > 0
                                    ? () {
                                        setS(() {
                                          final tmp = active[idx - 1];
                                          active[idx - 1] = active[idx];
                                          active[idx] = tmp;
                                        });
                                        save();
                                      }
                                    : null,
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                icon: Icon(Icons.keyboard_arrow_down_rounded, size: 20, color: idx < active.length - 1 ? cText : Colors.white24),
                                onPressed: idx < active.length - 1
                                    ? () {
                                        setS(() {
                                          final tmp = active[idx + 1];
                                          active[idx + 1] = active[idx];
                                          active[idx] = tmp;
                                        });
                                        save();
                                      }
                                    : null,
                              ),
                            ],
                          ]),
                        );
                      },
                    ),
                  ),
                ]),
              ),
            ),
          );
        },
      ),
    );
  }

  // ---------------------------------------------------------------- snippets add/run

  void _runSnippet(String cmd) {
    HapticFeedback.selectionClick();
    s.send('$cmd\r');
    if (_snipPopup) setState(() => _snipPopup = false);
  }

  void _addSnippetDialog() {
    final nameC = TextEditingController();
    final cmdC = TextEditingController();
    showDialog(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(t('addSnippet'), style: const TextStyle(fontSize: 16)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: nameC,
            decoration: InputDecoration(labelText: t('name'), hintText: 'status xray'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: cmdC,
            textDirection: TextDirection.ltr,
            style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
            decoration: InputDecoration(labelText: t('cmdLabel'), hintText: t('cmdPh')),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: Text(t('cancel'))),
          FilledButton(
            onPressed: () {
              final cmd = cmdC.text.trim();
              if (cmd.isEmpty) return;
              final name = nameC.text.trim().isEmpty ? cmd : nameC.text.trim();
              final list = AppState.I.snippets.map((e) => Map<String, String>.from(e)).toList()..add({'n': name, 'c': cmd});
              AppState.I.setSnippets(list);
              Navigator.pop(d);
            },
            child: Text(t('save')),
          ),
        ],
      ),
    );
  }

  void _deleteSnippet(int idx) {
    final list = AppState.I.snippets.map((e) => Map<String, String>.from(e)).toList();
    if (idx < 0 || idx >= list.length) return;
    list.removeAt(idx);
    AppState.I.setSnippets(list);
    HapticFeedback.mediumImpact();
  }

  // ---------------------------------------------------------------- connect / auth

  Future<void> _connect({String? password, bool askedPassword = false, bool install = false, bool remember = false}) async {
    s.term.write('\x1b[90m${t('connecting')} ${server.addr}\x1b[0m\r\n');
    try {
      await s.connect(this, password: password);
      if (askedPassword && password != null && password.isNotEmpty) {
        if (remember) {
          await AppState.I.savePassword(server.id, password);
          if (server.pass != password) {
            server.pass = password;
            AppState.I.saveServer(server);
          }
        }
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

  Future<(String, bool, bool)?> _askPassword() async {
    if (!mounted) return null;
    final pw = TextEditingController();
    var install = true, remember = true, hide = true;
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

  // ---------------------------------------------------------------- sessions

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
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(12, 8, 12, 12), children: [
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
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: Text(t('sessions'), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
              TextButton.icon(
                onPressed: () {
                  Navigator.pop(c);
                  _newSession();
                },
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(t('add')),
              ),
            ]),
            const SizedBox(height: 8),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 2.3,
              children: [
                for (final o in Sess.open)
                  Material(
                    color: identical(o, s) ? cAccent.withValues(alpha: .15) : cCard,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: identical(o, s) ? cAccent : cLine)),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () {
                        Navigator.pop(c);
                        if (!identical(o, s)) _openSession(o);
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Row(children: [
                          Icon(Icons.circle, size: 8, color: o.state == SessState.connected ? cOk : (o.state == SessState.closed ? cDanger : cWarn)),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(o.server.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                              Text(o.server.host,
                                  maxLines: 1,
                                  textDirection: TextDirection.ltr,
                                  style: const TextStyle(fontSize: 10.5, color: cMuted, fontFamily: 'JetBrainsMono')),
                            ]),
                          ),
                          InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: () {
                              Navigator.pop(c);
                              final closingCurrent = identical(o, s);
                              o.close();
                              if (closingCurrent && mounted) Navigator.pop(context);
                            },
                            child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.close_rounded, size: 16, color: cMuted)),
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
    final kbOpen = MediaQuery.viewInsetsOf(context).bottom > 40;
    return Scaffold(
      backgroundColor: Colors.black,
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        child: Column(children: [
          _topBar(),
          Expanded(child: _panes()),
          AppState.I.dockCollapsed ? _collapsedDock(kbOpen) : _expandedDock(kbOpen),
        ]),
      ),
    );
  }

  /// Ultra-slim 34px OLED top bar
  Widget _topBar() {
    final st = s.state;
    final dot = st == SessState.connected ? cOk : (st == SessState.closed ? cDanger : cWarn);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: const BoxDecoration(
          color: Color(0xFF07090E),
          border: Border(bottom: BorderSide(color: Color(0x14FFFFFF))),
        ),
        child: Row(children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => Navigator.pop(context),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Icon(Icons.chevron_left_rounded, size: 22, color: cMuted),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: st == SessState.closed ? () => _connect() : _sessions,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  st == SessState.connecting
                      ? const SizedBox(width: 11, height: 11, child: CircularProgressIndicator(strokeWidth: 1.8, color: cWarn))
                      : Icon(st == SessState.closed ? Icons.refresh_rounded : Icons.circle, size: st == SessState.closed ? 14 : 8, color: dot),
                  const SizedBox(width: 6),
                  Container(width: 7, height: 7, decoration: BoxDecoration(color: hexColor(server.color), borderRadius: BorderRadius.circular(2))),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      st == SessState.closed ? t('reconnect') : server.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: cText),
                    ),
                  ),
                  if (_liveFont != null) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(color: Colors.white10, borderRadius: BorderRadius.circular(4)),
                      child: Text('${_liveFont!.toStringAsFixed(1)}pt', style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 10, color: Color(0xFF38BDF8))),
                    ),
                  ],
                ]),
              ),
            ),
          ),
          const SizedBox(width: 6),
          // Native Text Select Sheet button
          InkWell(
            borderRadius: BorderRadius.circular(7),
            onTap: _openSelectSheet,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: cAccent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: cAccent.withValues(alpha: 0.35)),
              ),
              child: const Text('Select', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Color(0xFF4ADE80))),
            ),
          ),
          if (_wide && Sess.open.length > 1) ...[
            const SizedBox(width: 6),
            InkWell(
              borderRadius: BorderRadius.circular(7),
              onTap: () {
                AppState.I.setSplit(!AppState.I.split);
                toast(AppState.I.split ? t('splitOn') : t('splitOff'));
                _re();
              },
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.06), borderRadius: BorderRadius.circular(7)),
                child: Icon(Icons.vertical_split_rounded, size: 15, color: AppState.I.split ? cAccent : cMuted),
              ),
            ),
          ],
          const SizedBox(width: 6),
          InkWell(
            borderRadius: BorderRadius.circular(7),
            onTap: _sessions,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
              decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.06), borderRadius: BorderRadius.circular(7)),
              child: Text('${Sess.open.length}', style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11, color: cText, fontWeight: FontWeight.w600)),
            ),
          ),
          const SizedBox(width: 4),
          InkWell(
            borderRadius: BorderRadius.circular(7),
            onTap: () {
              s.close();
              Navigator.pop(context);
            },
            child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.close_rounded, size: 17, color: cMuted)),
          ),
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
    final first = Sess.open.indexOf(s) < Sess.open.indexOf(o);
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
            height: 24,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            color: const Color(0x08FFFFFF),
            child: Row(children: [
              Container(width: 7, height: 7, decoration: BoxDecoration(color: hexColor(color), shape: BoxShape.circle)),
              const SizedBox(width: 7),
              Expanded(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: on ? cText : cMuted))),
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
              autofocus: false,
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
                onTap: () => setState(() => _gesture = false),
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
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        const Icon(Icons.copy_rounded, size: 16, color: Color(0xFF0B0E13)),
                        const SizedBox(width: 6),
                        Text(t('copy'), style: const TextStyle(fontSize: 13, color: Color(0xFF0B0E13), fontWeight: FontWeight.w700, fontFamily: 'Vazirmatn')),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
          if (_showPadToast)
            Positioned.fill(
              child: IgnorePointer(
                child: Center(
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 28),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xE60E1422),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0x7738BDF8)),
                    ),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.open_with_rounded, size: 16, color: Color(0xFF38BDF8)),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(t('trackpadHint'),
                            textAlign: TextAlign.center, style: const TextStyle(fontSize: 12, color: Color(0xFFE0F2FE), fontFamily: 'Vazirmatn')),
                      ),
                    ]),
                  ),
                ),
              ),
            ),
          if (_selectMode)
            Positioned.fill(
              child: Container(
                color: Colors.black,
                child: Column(children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: const BoxDecoration(
                      color: Color(0xFF0E1522),
                      border: Border(bottom: BorderSide(color: Color(0x2238BDF8))),
                    ),
                    child: Row(children: [
                      const Icon(Icons.select_all_rounded, size: 15, color: Color(0xFF4ADE80)),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(t('selectHint'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11.5, color: Color(0xFFCBD5E1), fontFamily: 'Vazirmatn')),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8)),
                        onPressed: () {
                          if (_selectBuf.isNotEmpty) {
                            Clipboard.setData(ClipboardData(text: _selectBuf));
                            toast(t('copied'));
                          }
                          setState(() => _selectMode = false);
                        },
                        child: Text(t('copyAll'), style: const TextStyle(fontSize: 11.5, color: Color(0xFF38BDF8), fontFamily: 'Vazirmatn')),
                      ),
                      const SizedBox(width: 4),
                      InkWell(
                        borderRadius: BorderRadius.circular(7),
                        onTap: () => setState(() => _selectMode = false),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(color: const Color(0xFF4ADE80), borderRadius: BorderRadius.circular(7)),
                          child: Text(t('close'), style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFF052E16), fontFamily: 'Vazirmatn')),
                        ),
                      ),
                    ]),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      reverse: true,
                      padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
                      child: SizedBox(
                        width: double.infinity,
                        child: SelectableText(
                          _selectBuf.isEmpty ? ' ' : _selectBuf,
                          style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: _font, height: 1.25, color: const Color(0xFFE2E8F0)),
                        ),
                      ),
                    ),
                  ),
                ]),
              ),
            ),
          if (_snipPopup)
            Positioned(
              bottom: 8,
              left: 8,
              right: 8,
              child: _snippetsFloatingPopup(),
            ),
        ]),
      ),
    );
  }

  Widget _snippetsFloatingPopup() {
    final snips = AppState.I.snippets;
    return Material(
      color: const Color(0xFF111723),
      elevation: 10,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white12),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Icon(Icons.bolt_rounded, size: 15, color: Color(0xFF38BDF8)),
            const SizedBox(width: 4),
            Expanded(child: Text(t('snippets'), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF38BDF8), fontFamily: 'Vazirmatn'))),
            InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: _addSnippetDialog,
              child: const Padding(padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2), child: Text('+ Add', style: TextStyle(fontSize: 11.5, color: Color(0xFF4ADE80), fontWeight: FontWeight.w600))),
            ),
            InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: () => setState(() => _snipPopup = false),
              child: const Padding(padding: EdgeInsets.all(2), child: Icon(Icons.close_rounded, size: 16, color: cMuted)),
            ),
          ]),
          const SizedBox(height: 8),
          if (snips.isEmpty)
            Text(t('noSnippets'), style: const TextStyle(fontSize: 11.5, color: cMuted, fontFamily: 'Vazirmatn'))
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var i = 0; i < snips.length; i++)
                  GestureDetector(
                    onLongPress: () => _deleteSnippet(i),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => _runSnippet(snips[i]['c'] ?? ''),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1A2232),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Text(snips[i]['n'] ?? '', style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, color: cText)),
                      ),
                    ),
                  ),
              ],
            ),
        ]),
      ),
    );
  }

  // ---------------------------------------------------------------- collapsible dock

  Widget _pill({required Widget child, required VoidCallback onTap, bool active = false, Color? accent}) {
    final ac = accent ?? const Color(0xFF38BDF8);
    return Material(
      color: active ? ac.withValues(alpha: 0.18) : const Color(0xFF151B26),
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: active ? ac.withValues(alpha: 0.5) : const Color(0x14FFFFFF)),
          ),
          child: child,
        ),
      ),
    );
  }

  /// Collapsed mini-bar: Trackpad + Keyboard + Snippets + Up arrow to expand
  Widget _collapsedDock(bool kbOpen) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: const BoxDecoration(
          color: Color(0xFF0A0E15),
          border: Border(top: BorderSide(color: Color(0x16FFFFFF))),
        ),
        child: Row(children: [
          _pill(
            active: _gesture,
            onTap: _toggleTrackpad,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.open_with_rounded, size: 14, color: _gesture ? const Color(0xFF7DD3FC) : cText),
              const SizedBox(width: 5),
              Text('Trackpad', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: _gesture ? const Color(0xFF7DD3FC) : cText)),
            ]),
          ),
          const SizedBox(width: 6),
          _pill(
            active: kbOpen,
            onTap: _toggleKeyboard,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.keyboard_rounded, size: 14, color: kbOpen ? const Color(0xFF7DD3FC) : cText),
              const SizedBox(width: 5),
              Text('Keyboard', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: kbOpen ? const Color(0xFF7DD3FC) : cText)),
            ]),
          ),
          const SizedBox(width: 6),
          _pill(
            active: _snipPopup,
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() => _snipPopup = !_snipPopup);
            },
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.bolt_rounded, size: 14, color: Color(0xFF38BDF8)),
              const SizedBox(width: 3),
              const Text('Snippets', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: Color(0xFF7DD3FC))),
            ]),
          ),
          const Spacer(),
          _pill(
            active: true,
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() => _snipPopup = false);
              AppState.I.setDockCollapsed(false);
            },
            child: const Icon(Icons.keyboard_arrow_up_rounded, size: 18, color: Color(0xFF7DD3FC)),
          ),
        ]),
      ),
    );
  }

  /// Expanded dock: slim control strip + compact customizable keycap row
  Widget _expandedDock(bool kbOpen) {
    Widget modeBtn(String id, String label) {
      final on = _dockMode == id;
      return InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: () {
          HapticFeedback.selectionClick();
          setState(() {
            _dockMode = id;
            _snipPopup = false;
          });
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: on ? const Color(0x3038BDF8) : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Text(label, style: TextStyle(fontSize: 11, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: on ? const Color(0xFF7DD3FC) : cMuted)),
        ),
      );
    }

    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
        decoration: const BoxDecoration(
          color: Color(0xFF0A0E15),
          border: Border(top: BorderSide(color: Color(0x16FFFFFF))),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          // Top slim control row
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 5, 8, 4),
            child: Row(children: [
              modeBtn('keys', 'Keys'),
              const SizedBox(width: 2),
              modeBtn('snip', 'Snippets'),
              const SizedBox(width: 2),
              modeBtn('sym', 'Sym'),
              const Spacer(),
              _pill(
                active: _gesture,
                onTap: _toggleTrackpad,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.open_with_rounded, size: 13, color: _gesture ? const Color(0xFF7DD3FC) : cText),
                  const SizedBox(width: 4),
                  Text('Pad', style: TextStyle(fontSize: 11, color: _gesture ? const Color(0xFF7DD3FC) : cText)),
                ]),
              ),
              const SizedBox(width: 5),
              _pill(
                active: kbOpen,
                onTap: _toggleKeyboard,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.keyboard_rounded, size: 13, color: kbOpen ? const Color(0xFF7DD3FC) : cText),
                  const SizedBox(width: 4),
                  Text('KB', style: TextStyle(fontSize: 11, color: kbOpen ? const Color(0xFF7DD3FC) : cText)),
                ]),
              ),
              const SizedBox(width: 5),
              _pill(
                onTap: _openCustomizeKeys,
                child: const Icon(Icons.tune_rounded, size: 14, color: cMuted),
              ),
              const SizedBox(width: 5),
              _pill(
                onTap: () {
                  HapticFeedback.selectionClick();
                  AppState.I.setDockCollapsed(true);
                },
                child: const Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: cText),
              ),
            ]),
          ),
          // Bottom compact keycap / snippet / symbol strip
          SizedBox(
            height: 36,
            child: _dockMode == 'keys'
                ? _keysStrip()
                : _dockMode == 'snip'
                    ? _snippetsStrip()
                    : _symbolsStrip(),
          ),
          const SizedBox(height: 4),
        ]),
      ),
    );
  }

  Widget _keycap({required String label, required VoidCallback onTap, bool active = false, Color? color, bool repeatable = false, String? repeatId}) {
    final bg = active ? const Color(0x3338BDF8) : const Color(0xFF161C27);
    final border = active ? const Color(0x8838BDF8) : const Color(0x16FFFFFF);
    final fg = active ? const Color(0xFF7DD3FC) : (color ?? cText);
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: GestureDetector(
        onTap: onTap,
        onLongPressStart: repeatable && repeatId != null ? (_) => _startRepeat(repeatId) : null,
        onLongPressEnd: repeatable ? (_) => _stopRepeat() : null,
        onLongPressCancel: repeatable ? _stopRepeat : null,
        child: Container(
          constraints: const BoxConstraints(minWidth: 34),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: border),
          ),
          child: Text(label, style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, fontWeight: FontWeight.w600, color: fg)),
        ),
      ),
    );
  }

  Widget _keysStrip() {
    final ids = AppState.I.termKeys.where(_keySpecById.containsKey).toList();
    return ListView.builder(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      itemCount: ids.length,
      itemBuilder: (c, i) {
        final spec = _keySpecById[ids[i]]!;
        final active = (spec.id == 'ctrl' && s.ctrl.value) || (spec.id == 'alt' && s.alt.value);
        return _keycap(
          label: spec.label,
          active: active,
          color: spec.color,
          repeatable: spec.repeatable,
          repeatId: spec.id,
          onTap: () => _fireKey(spec.id),
        );
      },
    );
  }

  Widget _snippetsStrip() {
    final snips = AppState.I.snippets;
    return ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      children: [
        for (var i = 0; i < snips.length; i++)
          GestureDetector(
            onLongPress: () => _deleteSnippet(i),
            child: _keycap(
              label: snips[i]['n'] ?? '',
              color: const Color(0xFF7DD3FC),
              onTap: () => _runSnippet(snips[i]['c'] ?? ''),
            ),
          ),
        _keycap(
          label: '+ Add',
          color: const Color(0xFF4ADE80),
          onTap: _addSnippetDialog,
        ),
      ],
    );
  }

  Widget _symbolsStrip() {
    return ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      children: [
        for (final ch in _symbolChars)
          _keycap(
            label: ch,
            onTap: () {
              HapticFeedback.selectionClick();
              s.send(ch);
            },
          ),
      ],
    );
  }

  // pure OLED dark terminal palette
  static const _theme = TerminalTheme(
    cursor: Color(0xFF38BDF8),
    selection: Color(0x4D38BDF8),
    foreground: Color(0xFFE2E8F0),
    background: Color(0xFF000000),
    black: Color(0xFF1C212B),
    red: Color(0xFFFF6B7A),
    green: Color(0xFF3DDC97),
    yellow: Color(0xFFF5C46B),
    blue: Color(0xFF5AA9FF),
    magenta: Color(0xFFC792EA),
    cyan: Color(0xFF4FD1C5),
    white: Color(0xFFE2E8F0),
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
}
