// LevxRemoto: aviso de versao nova (baixa do GitHub, confere a assinatura e abre o instalador).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../common.dart';
import '../../models/platform_model.dart';

const String _kApi =
    'https://api.github.com/repos/LevxRemoto/LevxRemoto/releases/tags/levx';

List<int>? _versao(String s) {
  final p = s.trim().split('.');
  if (p.length != 3) return null;
  final n = p.map((e) => int.tryParse(e)).toList();
  if (n.any((e) => e == null)) return null;
  return n.map((e) => e!).toList();
}

bool _maior(List<int> a, List<int> b) {
  for (int i = 0; i < 3; i++) {
    if (a[i] != b[i]) return a[i] > b[i];
  }
  return false;
}

class LevxCardAtualizacao extends StatefulWidget {
  const LevxCardAtualizacao({Key? key}) : super(key: key);
  @override
  State<LevxCardAtualizacao> createState() => _LevxCardAtualizacaoState();
}

class _LevxCardAtualizacaoState extends State<LevxCardAtualizacao> {
  String _nova = '';
  String _nomeArq = '';
  String _url = '';
  String _sha = '';
  bool _baixando = false;
  double _prog = 0;
  String _msg = '';
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (Platform.isWindows) {
      Future.delayed(const Duration(seconds: 6), _verificar);
      _timer = Timer.periodic(const Duration(hours: 6), (_) => _verificar());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _verificar() async {
    if (_baixando) return;
    HttpClient? c;
    try {
      final atual = _versao(await bind.mainGetVersion());
      if (atual == null) return;
      final flavor = bind.isOutgoingOnly() ? 'Tecnico' : 'Cliente';
      final re = RegExp('^LevxRemoto-$flavor-v(\\d+\\.\\d+\\.\\d+)-x86_64\\.exe\$');
      c = HttpClient()..connectionTimeout = const Duration(seconds: 15);
      final req = await c.getUrl(Uri.parse(_kApi));
      req.headers.set('Accept', 'application/vnd.github+json');
      req.headers.set('User-Agent', 'LevxRemoto');
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      if (resp.statusCode != 200) return;
      final j = jsonDecode(body);
      List<int>? melhor;
      Map? ativo;
      for (final a in (j['assets'] as List)) {
        final m = re.firstMatch((a['name'] ?? '').toString());
        if (m == null) continue;
        final v = _versao(m.group(1)!);
        if (v == null) continue;
        if (melhor == null || _maior(v, melhor)) {
          melhor = v;
          ativo = a as Map;
        }
      }
      if (melhor == null || ativo == null || !_maior(melhor, atual)) {
        if (mounted && _nova.isNotEmpty) setState(() => _nova = '');
        return;
      }
      final Map aa = ativo;
      final List<int> mm = melhor;
      final dig = (aa['digest'] ?? '').toString().toLowerCase();
      if (!mounted) return;
      setState(() {
        _nova = mm.join('.');
        _nomeArq = aa['name'].toString();
        _url = aa['browser_download_url'].toString();
        _sha = dig.startsWith('sha256:') ? dig.substring(7) : '';
      });
    } catch (_) {
    } finally {
      c?.close(force: true);
    }
  }

  Future<void> _atualizar() async {
    if (_baixando) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Atualizar agora?'),
        content: const Text(
            'O programa será fechado para instalar a versão nova. Se houver uma sessão ou gravação aberta, ela será encerrada.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancelar')),
          TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Continuar')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() {
      _baixando = true;
      _prog = 0;
      _msg = 'Baixando...';
    });
    HttpClient? c;
    try {
      final dir = Directory('${Directory.systemTemp.path}\\levx-update');
      if (!await dir.exists()) await dir.create(recursive: true);
      final arq = File('${dir.path}\\$_nomeArq');
      if (await arq.exists()) await arq.delete();
      c = HttpClient()..connectionTimeout = const Duration(seconds: 20);
      final req = await c.getUrl(Uri.parse(_url));
      req.headers.set('User-Agent', 'LevxRemoto');
      final resp = await req.close();
      if (resp.statusCode != 200) {
        throw 'o GitHub respondeu ${resp.statusCode}';
      }
      final total = resp.contentLength;
      int lido = 0;
      final sink = arq.openWrite();
      await for (final parte in resp) {
        sink.add(parte);
        lido += parte.length;
        if (total > 0 && mounted) setState(() => _prog = lido / total);
      }
      await sink.close();
      if (mounted) setState(() => _msg = 'Conferindo o arquivo...');
      if (_sha.isNotEmpty) {
        final r = await Process.run('certutil', ['-hashfile', arq.path, 'SHA256']);
        final linhas = r.stdout.toString().split(RegExp(r'\r?\n'));
        final hash = linhas.length > 1
            ? linhas[1].replaceAll(' ', '').trim().toLowerCase()
            : '';
        if (hash != _sha) {
          try {
            await arq.delete();
          } catch (_) {}
          throw 'o arquivo baixado não confere com o publicado';
        }
      }
      // fecha o programa antigo e so depois abre o instalador (com o antigo
      // aberto, a janela de atualizacao nao aparece)
      final nomeExe = Platform.resolvedExecutable.split('\\').last;
      final bat = File('${dir.path}\\levx-atualizar.bat');
      await bat.writeAsString(
          '@echo off\r\nchcp 65001 >nul\r\nping -n 3 127.0.0.1 >nul\r\ntaskkill /F /IM "$nomeExe" >nul 2>&1\r\nping -n 3 127.0.0.1 >nul\r\nstart "" "${arq.path}"\r\nexit\r\n',
          flush: true);
      if (mounted) {
        setState(() {
          _baixando = false;
          _msg =
              'Fechando o programa para abrir a atualização. Na janela nova, clique em "Iniciar atualização".';
        });
      }
      try {
        await Process.start('cmd.exe', ['/c', 'call', bat.path],
            mode: ProcessStartMode.detached);
      } catch (_) {
        await Process.start(arq.path, [], mode: ProcessStartMode.detached);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _baixando = false;
          _msg = 'Não deu para atualizar: $e';
        });
      }
    } finally {
      c?.close(force: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_nova.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(top: 12, left: 16, right: 16),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF910EE2),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('Atualização disponível',
              style: TextStyle(
                  color: Colors.white, fontWeight: FontWeight.w600, fontSize: 15)),
          const SizedBox(height: 6),
          Text('Saiu a versão $_nova. Atualize para ter as novidades.',
              style: const TextStyle(color: Colors.white, fontSize: 13)),
          if (_baixando) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(
                value: _prog > 0 ? _prog : null,
                color: Colors.white,
                backgroundColor: Colors.white24),
          ],
          if (_msg.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(_msg, style: const TextStyle(color: Colors.white, fontSize: 12.5)),
          ],
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Colors.white)),
              onPressed: _baixando ? null : _atualizar,
              child: Text(_baixando ? 'Baixando...' : 'Atualizar agora'),
            ),
          ),
        ],
      ),
    );
  }
}
