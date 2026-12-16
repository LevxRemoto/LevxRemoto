// LevxRemoto Tecnico: escolha do microfone antes de iniciar a gravacao da sessao.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../common.dart';
import '../../models/platform_model.dart';

const Color _roxo = Color(0xFF910EE2);
const String _kOpcao = 'levx-mic';
const String _kNenhum = '__nenhum__';

/// Mostra a janela de escolha do microfone. Devolve true se o tecnico confirmou
/// (a escolha fica salva) e false se cancelou.
Future<bool> levxEscolherMicrofone(OverlayDialogManager dm) async {
  if (!Platform.isWindows) return true;
  final c = Completer<bool>();
  void fim(bool v, void Function([dynamic]) close) {
    if (!c.isCompleted) c.complete(v);
    close();
  }

  dm.show((setState, close, context) {
    return CustomAlertDialog(
      title: const Text('Iniciar gravação'),
      content: _MicBody(
        ok: () => fim(true, close),
        cancelar: () => fim(false, close),
      ),
      contentBoxConstraints: const BoxConstraints(maxWidth: 460),
      onCancel: () => fim(false, close),
    );
  }, tag: 'levx-escolher-mic');
  return c.future;
}

class _MicBody extends StatefulWidget {
  final VoidCallback ok;
  final VoidCallback cancelar;
  const _MicBody({required this.ok, required this.cancelar});
  @override
  State<_MicBody> createState() => _MicBodyState();
}

class _MicBodyState extends State<_MicBody> {
  bool _carregando = true;
  List<String> _mics = [];
  String _padrao = '';
  String _sel = ''; // vazio = sem microfone
  String _teste = '';
  bool _testando = false;
  String _erro = '';

  @override
  void initState() {
    super.initState();
    _carregar();
  }

  Future<String?> _rodar(List<String> args, int esperaMs) async {
    final out = File(
        '${Directory.systemTemp.path}\\levx-mic-${DateTime.now().microsecondsSinceEpoch}.txt');
    try {
      await Process.start(
          Platform.resolvedExecutable, [args[0], out.path, ...args.sublist(1)]);
      final fim = DateTime.now().add(Duration(milliseconds: esperaMs));
      while (DateTime.now().isBefore(fim)) {
        await Future.delayed(const Duration(milliseconds: 250));
        if (await out.exists()) {
          await Future.delayed(const Duration(milliseconds: 150));
          final t = await out.readAsString();
          if (t.trim().isNotEmpty) {
            try {
              await out.delete();
            } catch (_) {}
            return t;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> _carregar() async {
    final t = await _rodar(['--levx-mics'], 10000);
    if (!mounted) return;
    if (t == null) {
      setState(() {
        _carregando = false;
        _erro = 'Não consegui listar os microfones. Você pode gravar só a tela.';
      });
      return;
    }
    try {
      final j = jsonDecode(t);
      final mics = (j['mics'] as List).map((e) => e.toString()).toList();
      final padrao = (j['padrao'] ?? '').toString();
      final salvo = bind.mainGetLocalOption(key: _kOpcao);
      String sel;
      if (salvo == _kNenhum) {
        sel = '';
      } else if (salvo.isNotEmpty && mics.contains(salvo)) {
        sel = salvo;
      } else if (padrao.isNotEmpty && mics.contains(padrao)) {
        sel = padrao;
      } else {
        sel = mics.isNotEmpty ? mics.first : '';
      }
      setState(() {
        _mics = mics;
        _padrao = padrao;
        _sel = sel;
        _carregando = false;
        if (mics.isEmpty) {
          _erro = 'Nenhum microfone encontrado neste computador.';
        }
      });
    } catch (_) {
      setState(() {
        _carregando = false;
        _erro = 'Não consegui ler a lista de microfones.';
      });
    }
  }

  Future<void> _testar() async {
    if (_sel.isEmpty) return;
    setState(() {
      _testando = true;
      _teste = 'Fale algo por 2 segundos...';
    });
    final t = await _rodar(['--levx-mictest', _sel], 12000);
    if (!mounted) return;
    String msg;
    if (t == null) {
      msg = 'O teste não respondeu. Tente de novo.';
    } else if (t.startsWith('OK')) {
      final n = int.tryParse(t.replaceAll('OK', '').trim()) ?? 0;
      msg = n < 2
          ? 'Nenhum som captado. Confira se o microfone está ligado e fale durante o teste.'
          : 'Microfone funcionando (nível $n%).';
    } else {
      msg = t.trim();
    }
    setState(() {
      _testando = false;
      _teste = msg;
    });
  }

  void _iniciar() {
    bind.mainSetLocalOption(key: _kOpcao, value: _sel.isEmpty ? _kNenhum : _sel);
    widget.ok();
  }

  @override
  Widget build(BuildContext context) {
    if (_carregando) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Row(children: [
          SizedBox(width: 20, height: 20, child: CircularProgressIndicator()),
          SizedBox(width: 12),
          Text('Procurando microfones...'),
        ]),
      );
    }
    final itens = <DropdownMenuItem<String>>[
      const DropdownMenuItem(value: '', child: Text('Sem microfone (gravar só a tela)')),
      ..._mics.map((m) => DropdownMenuItem(
          value: m,
          child: Text(m == _padrao ? '$m (padrão)' : m,
              overflow: TextOverflow.ellipsis))),
    ];
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Qual microfone você quer usar na gravação?'),
          const SizedBox(height: 8),
          DropdownButton<String>(
            isExpanded: true,
            value: itens.any((i) => i.value == _sel) ? _sel : '',
            items: itens,
            onChanged: _testando ? null : (v) => setState(() {
                  _sel = v ?? '';
                  _teste = '';
                }),
          ),
          const SizedBox(height: 4),
          Row(children: [
            OutlinedButton(
                onPressed: (_sel.isEmpty || _testando) ? null : _testar,
                child: const Text('Testar microfone')),
            const SizedBox(width: 12),
            if (_testando)
              const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          ]),
          if (_teste.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(_teste, style: const TextStyle(fontSize: 13)),
          ],
          if (_erro.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(_erro, style: const TextStyle(color: Colors.red, fontSize: 13)),
          ],
          const SizedBox(height: 10),
          const Text(
            'Só a sua voz é gravada pelo microfone. O som do computador do cliente fica separado, e você escolhe se inclui ou não ao gerar o vídeo. Use fone de ouvido para a voz do cliente não voltar pelo microfone.',
            style: TextStyle(fontSize: 12.5),
          ),
          const SizedBox(height: 12),
          Wrap(spacing: 8, alignment: WrapAlignment.end, children: [
            TextButton(onPressed: widget.cancelar, child: const Text('Cancelar')),
            ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _roxo),
                onPressed: _testando ? null : _iniciar,
                child: const Text('Iniciar gravação',
                    style: TextStyle(color: Colors.white))),
          ]),
        ],
      ),
    );
  }
}
