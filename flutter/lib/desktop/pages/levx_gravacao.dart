// LevxRemoto: janela de pos-gravacao (zoom, cursor, audio, compressao, link).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../common.dart';
import 'levx_tecnico_page.dart';
import 'levx_formulario.dart';

const _roxo = Color(0xFF910EE2);

void levxMostrarGravacao(OverlayDialogManager dialogManager, String dir, String rid,
    String nome) {
  dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
      title: const Text('Gravação encerrada'),
      content: _GravBody(dir: dir, rid: rid, nome: nome, fechar: close),
      contentBoxConstraints: const BoxConstraints(maxWidth: 460),
    );
  }, tag: 'levx-gravacao-salva');
}

class _GravBody extends StatefulWidget {
  final String dir, rid, nome;
  final void Function([dynamic]) fechar;
  const _GravBody(
      {required this.dir,
      required this.rid,
      required this.nome,
      required this.fechar});
  @override
  State<_GravBody> createState() => _GravBodyState();
}

class _GravBodyState extends State<_GravBody> {
  String? _meta; // caminho do .json
  bool _procurando = true;
  bool _zoom = true, _cursor = true, _audio = true, _mic = true;
  bool _ruido = true;
  int _ganho = 100;
  bool _temAudio = false, _temMic = false;
  String _micErro = '';
  String _qual = 'wa';
  bool _gerando = false;
  int _prog = 0;
  String _erro = '';
  String? _final;
  String _link = '';
  bool _enviando = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _acharMeta();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _acharMeta() async {
    // espera ate ~10 s o arquivo .json da gravacao aparecer
    for (int i = 0; i < 20 && mounted; i++) {
      try {
        final d = Directory(widget.dir);
        if (await d.exists()) {
          File? melhor;
          DateTime? t;
          await for (final e in d.list()) {
            if (e is File) {
              final n = e.uri.pathSegments.last;
              if (n.startsWith('levx-') && n.endsWith('.json')) {
                final m = await e.lastModified();
                if (t == null || m.isAfter(t)) {
                  t = m;
                  melhor = e;
                }
              }
            }
          }
          if (melhor != null &&
              DateTime.now().difference(t!).inSeconds < 120) {
            bool temAudio = true, temMic = false;
            String micErro = '';
            try {
              final j = jsonDecode(await melhor!.readAsString());
              temAudio = j['has_audio'] == true;
              temMic = j['has_mic'] == true;
              micErro = (j['mic_erro'] ?? '').toString();
            } catch (_) {}
            if (mounted) {
              setState(() {
                _meta = melhor!.path;
                _procurando = false;
                _temAudio = temAudio;
                _temMic = temMic;
                _micErro = micErro;
                _mic = temMic;
                _audio = temAudio && !temMic;
              });
            }
            return;
          }
        }
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 500));
    }
    if (mounted) setState(() => _procurando = false);
  }

  String get _base => _meta!.substring(0, _meta!.length - 5);

  Future<void> _gerar() async {
    if (_meta == null) return;
    setState(() {
      _gerando = true;
      _prog = 0;
      _erro = '';
      _final = null;
      _link = '';
    });
    try {
      for (final ext in ['.progress', '.result']) {
        final f = File(_base + ext);
        if (await f.exists()) await f.delete();
      }
      await Process.start(Platform.resolvedExecutable, [
        '--levx-render',
        _meta!,
        _zoom ? '1' : '0',
        _cursor ? '1' : '0',
        (_audio && _temAudio) ? '1' : '0',
        _qual,
        (_mic && _temMic) ? '1' : '0',
        _ruido ? '1' : '0',
        _ganho.toString()
      ]);
    } catch (e) {
      setState(() {
        _gerando = false;
        _erro = 'Não consegui iniciar a geração: $e';
      });
      return;
    }
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 700), (_) async {
      try {
        final r = File(_base + '.result');
        if (await r.exists()) {
          final txt = (await r.readAsString()).trim();
          _timer?.cancel();
          if (!mounted) return;
          if (txt.isEmpty) return;
          setState(() {
            _gerando = false;
            if (txt.startsWith('ERRO')) {
              _erro = txt;
            } else {
              _final = txt;
              _prog = 100;
            }
          });
          return;
        }
        final p = File(_base + '.progress');
        if (await p.exists()) {
          final v = int.tryParse((await p.readAsString()).trim()) ?? 0;
          if (mounted) setState(() => _prog = v.clamp(0, 100));
        }
      } catch (_) {}
    });
  }

  Future<void> _enviar() async {
    final f = _final;
    if (f == null) return;
    if (levxGetToken().isEmpty) {
      setState(() => _erro =
          'Para gerar o link, entre na tela do Técnico (login do painel).');
      return;
    }
    setState(() {
      _enviando = true;
      _erro = '';
    });
    HttpClient? c;
    try {
      final file = File(f);
      final tam = await file.length();
      c = HttpClient()..connectionTimeout = const Duration(seconds: 20);
      final req = await c.postUrl(Uri.parse('$kLevxPainel/api/v1/gravacoes'));
      req.headers.set('Authorization', 'Bearer ${levxGetToken()}');
      req.headers.set('Content-Type', 'application/octet-stream');
      req.headers.set('X-Rid', Uri.encodeComponent(widget.rid));
      req.headers.set('X-Nome', Uri.encodeComponent(widget.nome));
      req.contentLength = tam;
      await req.addStream(file.openRead());
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      if (resp.statusCode == 200) {
        final j = jsonDecode(body);
        setState(() => _link = (j['link'] ?? '').toString());
        levxGravacaoPorId[widget.rid] = (j['id'] ?? '').toString();
      } else {
        setState(() => _erro = 'O painel recusou o envio (${resp.statusCode}).');
      }
    } catch (e) {
      setState(() => _erro = 'Falha ao enviar: $e');
    } finally {
      c?.close(force: true);
      if (mounted) setState(() => _enviando = false);
    }
  }

  Widget _chk(String t, bool v, void Function(bool) f) => CheckboxListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        activeColor: _roxo,
        title: Text(t),
        value: v,
        onChanged: _gerando ? null : (x) => f(x ?? false),
      );

  Widget _rad(String t, String v) => RadioListTile<String>(
        dense: true,
        contentPadding: EdgeInsets.zero,
        activeColor: _roxo,
        title: Text(t),
        value: v,
        groupValue: _qual,
        onChanged: _gerando ? null : (x) => setState(() => _qual = x ?? 'wa'),
      );

  @override
  Widget build(BuildContext context) {
    final pasta = widget.dir;
    if (_procurando) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Row(children: [
          SizedBox(width: 20, height: 20, child: CircularProgressIndicator()),
          SizedBox(width: 12),
          Text('Finalizando a gravação...'),
        ]),
      );
    }
    if (_meta == null) {
      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('O vídeo foi salvo na pasta:\n$pasta'),
        const SizedBox(height: 12),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          TextButton(
              onPressed: () {
                if (pasta.isNotEmpty) Process.run('explorer', [pasta]);
              },
              child: const Text('Abrir pasta')),
          TextButton(onPressed: widget.fechar, child: const Text('Fechar')),
        ])
      ]);
    }
    final kids = <Widget>[];
    if (_final == null) {
      kids.addAll([
        const Text('Escolha como quer o vídeo final:'),
        _chk('Zoom automático nos cliques', _zoom, (v) => setState(() => _zoom = v)),
        _chk('Cursor LevxRemoto (seta roxa)', _cursor, (v) => setState(() => _cursor = v)),
        if (_temMic)
          _chk('Incluir minha voz (microfone)', _mic, (v) => setState(() => _mic = v)),
        if (_temMic && _mic)
          _chk('Reduzir ruído do microfone', _ruido, (v) => setState(() => _ruido = v)),
        if (_temMic && _mic)
          Row(children: [
            const Text('Volume do microfone:  '),
            DropdownButton<int>(
              value: _ganho,
              items: const [
                DropdownMenuItem(value: 100, child: Text('Normal')),
                DropdownMenuItem(value: 150, child: Text('Mais alto (+50%)')),
                DropdownMenuItem(value: 200, child: Text('Alto (2x)')),
                DropdownMenuItem(value: 300, child: Text('Muito alto (3x)')),
                DropdownMenuItem(value: 400, child: Text('Máximo (4x)')),
              ],
              onChanged: _gerando ? null : (v) => setState(() => _ganho = v ?? 100),
            ),
          ]),
        if (_temAudio)
          _chk('Incluir o som do computador do cliente', _audio,
              (v) => setState(() => _audio = v)),
        if (!_temMic && !_temAudio)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              _micErro.isNotEmpty
                  ? 'Esta gravação ficou sem áudio: o microfone falhou ($_micErro).'
                  : 'Esta gravação não tem áudio: nenhum microfone foi escolhido e o cliente não enviou som.',
              style: const TextStyle(color: Colors.orange, fontSize: 13),
            ),
          ),
        const SizedBox(height: 4),
        const Text('Tamanho:'),
        _rad('WhatsApp (cerca de 10 MB por minuto)', 'wa'),
        _rad('Alta (cerca de 25 MB por minuto)', 'alta'),
        _rad('Original (maior qualidade, arquivo grande)', 'orig'),
      ]);
      if (_gerando) {
        kids.addAll([
          const SizedBox(height: 8),
          LinearProgressIndicator(value: _prog / 100, color: _roxo),
          const SizedBox(height: 4),
          Text('Gerando o vídeo... $_prog%'),
        ]);
      }
    } else {
      kids.addAll([
        const Text('Vídeo pronto!'),
        const SizedBox(height: 4),
        SelectableText(_final!),
      ]);
      if (_link.isNotEmpty) {
        kids.addAll([
          const SizedBox(height: 8),
          const Text('Link para o cliente:'),
          SelectableText(_link),
        ]);
      }
    }
    if (_erro.isNotEmpty) {
      kids.addAll([
        const SizedBox(height: 8),
        SelectableText(_erro, style: const TextStyle(color: Colors.red)),
      ]);
    }
    final acoes = <Widget>[];
    if (_final == null) {
      acoes.add(ElevatedButton(
          style: ElevatedButton.styleFrom(backgroundColor: _roxo),
          onPressed: _gerando ? null : _gerar,
          child: const Text('Gerar vídeo',
              style: TextStyle(color: Colors.white))));
    } else {
      if (_link.isEmpty) {
        acoes.add(ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: _roxo),
            onPressed: _enviando ? null : _enviar,
            child: Text(_enviando ? 'Enviando...' : 'Gerar link',
                style: const TextStyle(color: Colors.white))));
      } else {
        acoes.add(ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: _roxo),
            onPressed: () => launchUrl(Uri.parse(
                'https://wa.me/?text=${Uri.encodeComponent("Segue a gravação do atendimento: $_link")}')),
            child: const Text('Enviar no WhatsApp',
                style: TextStyle(color: Colors.white))));
      }
    }
    acoes.add(TextButton(
        onPressed: () {
          final p = _final != null
              ? File(_final!).parent.path
              : pasta;
          if (p.isNotEmpty) Process.run('explorer', [p]);
        },
        child: const Text('Abrir pasta')));
    acoes.add(TextButton(
        onPressed: _gerando ? null : widget.fechar, child: const Text('Fechar')));
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ...kids,
          const SizedBox(height: 12),
          Wrap(spacing: 4, alignment: WrapAlignment.end, children: acoes),
        ],
      ),
    );
  }
}
