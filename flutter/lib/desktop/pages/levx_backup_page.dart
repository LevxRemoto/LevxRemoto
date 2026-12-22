// LevxRemoto Cliente: tela "Backup" (computador Terminal ou Servidor do banco Firebird).
// Larga, acha sozinha o banco (.FDB), o gbak e a versao do Firebird, e testa a conexao.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:window_manager/window_manager.dart';

import '../../common.dart';

const _roxo = Color(0xFF910EE2);
const _verde = Color(0xFF2E9E6B);

String _g(String k) => bind.mainGetOptionSync(key: k);
Future<void> _s(String k, String v) => bind.mainSetOption(key: k, value: v);

/// Botao no painel esquerdo da tela inicial do Cliente.
Widget levxBotaoBackup(BuildContext context) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
    child: Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: () => levxAbrirBackup(),
        icon: const Icon(Icons.storage_rounded, size: 18, color: _roxo),
        label: const Text('Backup do banco', style: TextStyle(color: _roxo)),
      ),
    ),
  );
}

bool get _desktop =>
    Platform.isWindows || Platform.isLinux || Platform.isMacOS;

Future<void> levxAbrirBackup() async {
  Size? antes;
  try {
    if (_desktop) {
      antes = await windowManager.getSize();
      final novo = Size(antes.width < 760 ? 760 : antes.width,
          antes.height < 760 ? 760 : antes.height);
      if (novo.width != antes.width || novo.height != antes.height) {
        await windowManager.setSize(novo);
        await windowManager.center();
      }
    }
  } catch (_) {}
  final salvo = antes;
  gFFI.dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
      title: const Text('Backup do banco de dados'),
      content: _BackupForm(onClose: () async {
        close();
        try {
          if (salvo != null) {
            await windowManager.setSize(salvo);
            await windowManager.center();
          }
        } catch (_) {}
      }),
      contentBoxConstraints: const BoxConstraints(maxWidth: 680),
    );
  });
}

class _Achado {
  final String caminho;
  final int tamanho;
  final DateTime alterado;
  _Achado(this.caminho, this.tamanho, this.alterado);
}

String _tam(int b) {
  if (b >= 1073741824) return '${(b / 1073741824).toStringAsFixed(1)} GB';
  return '${(b / 1048576).toStringAsFixed(b >= 10485760 ? 0 : 1)} MB';
}

String _dia(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

class _BackupForm extends StatefulWidget {
  final VoidCallback onClose;
  const _BackupForm({required this.onClose});
  @override
  State<_BackupForm> createState() => _BackupFormState();
}

class _BackupFormState extends State<_BackupForm> {
  late String _papel;
  final _db = TextEditingController();
  final _host = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _gbak = TextEditingController();
  bool _mostrarSenha = false;
  bool _salvando = false;
  bool _buscando = false;
  bool _testando = false;
  bool _fechado = false;
  String _aviso = '';
  String _gbakAchado = '';
  String _fbVer = '';
  String _teste = '';
  bool _testeOk = false;
  final List<_Achado> _achados = [];

  @override
  void initState() {
    super.initState();
    final r = _g('levx-bk-role');
    _papel = r == 'servidor' ? 'servidor' : 'terminal';
    _db.text = _g('levx-bk-db');
    _host.text = _g('levx-bk-host');
    _user.text = _g('levx-bk-user').isEmpty ? 'SYSDBA' : _g('levx-bk-user');
    _pass.text = _g('levx-bk-pass');
    _gbak.text = _g('levx-bk-gbak');
    _fbVer = _g('levx-bk-fbver');
    if (_desktop) {
      _detectarGbak();
      if (_db.text.trim().isEmpty) _buscar();
    }
  }

  @override
  void dispose() {
    _fechado = true;
    _db.dispose();
    _host.dispose();
    _user.dispose();
    _pass.dispose();
    _gbak.dispose();
    super.dispose();
  }

  void _refresh() {
    if (!_fechado && mounted) setState(() {});
  }

  // ---------- gbak ----------
  String? _acharGbak() {
    final nome = Platform.isWindows ? 'gbak.exe' : 'gbak';
    final manual = _gbak.text.trim();
    if (manual.isNotEmpty && File(manual).existsSync()) return manual;
    final raizes = <String>[];
    if (Platform.isWindows) {
      for (final v in ['ProgramFiles', 'ProgramFiles(x86)', 'ProgramW6432']) {
        final p = Platform.environment[v];
        if (p != null && p.isNotEmpty) raizes.add(p);
      }
      raizes.add('C:\\');
    } else {
      raizes.addAll(['/opt', '/usr/lib', '/usr/local']);
    }
    final db = _db.text.trim();
    if (db.isNotEmpty) {
      try {
        final pasta = File(db).parent;
        raizes.add(pasta.path);
        raizes.add(pasta.parent.path);
      } catch (_) {}
    }
    for (final r in raizes) {
      try {
        final d = Directory(r);
        if (!d.existsSync()) continue;
        for (final e in d.listSync(followLinks: false)) {
          if (e is! Directory) continue;
          final n = e.path.toLowerCase();
          if (!(n.contains('firebird') || n.contains('fb_') || n.contains('fbserver'))) {
            continue;
          }
          for (final sub in ['', 'bin']) {
            final c = File(sub.isEmpty
                ? '${e.path}${Platform.pathSeparator}$nome'
                : '${e.path}${Platform.pathSeparator}$sub${Platform.pathSeparator}$nome');
            if (c.existsSync()) return c.path;
          }
        }
        final direto = File('$r${Platform.pathSeparator}$nome');
        if (direto.existsSync()) return direto.path;
      } catch (_) {}
    }
    final path = Platform.environment['PATH'];
    if (path != null) {
      for (final p in path.split(Platform.isWindows ? ';' : ':')) {
        if (p.isEmpty) continue;
        final c = File('$p${Platform.pathSeparator}$nome');
        try {
          if (c.existsSync()) return c.path;
        } catch (_) {}
      }
    }
    return null;
  }

  Future<void> _detectarGbak() async {
    String? g;
    try {
      g = _acharGbak();
    } catch (_) {}
    String ver = '';
    if (g != null) {
      try {
        final r = await Process.run(g, ['-z']).timeout(const Duration(seconds: 10));
        final m = RegExp(r'V(\d+)\.(\d+)').firstMatch('${r.stdout}\n${r.stderr}');
        if (m != null) ver = m.group(1)!;
      } catch (_) {}
    }
    _gbakAchado = g ?? '';
    if (ver.isNotEmpty) _fbVer = ver;
    _refresh();
  }

  // ---------- procurar o banco (.FDB) ----------
  static const _pular = {
    'windows',
    'program files',
    'program files (x86)',
    'programdata',
    'appdata',
    'node_modules',
    'system volume information',
    'recovery',
    '\$recycle.bin',
    'proc',
    'sys',
    'dev',
    'usr',
    'bin',
    'lib',
  };

  Future<void> _buscar() async {
    if (_buscando) return;
    _buscando = true;
    _achados.clear();
    _refresh();
    final raizes = <String>[];
    if (Platform.isWindows) {
      for (final l in 'CDEFGH'.split('')) {
        if (Directory('$l:\\').existsSync()) raizes.add('$l:\\');
      }
    } else {
      raizes.addAll(['/opt', '/srv', '/data', '/var/lib', '/home']);
    }
    final limite = DateTime.now().add(const Duration(seconds: 30));
    Future<void> rec(Directory d, int prof) async {
      if (_fechado || prof > 5 || _achados.length >= 30) return;
      if (DateTime.now().isAfter(limite)) return;
      List<FileSystemEntity> es;
      try {
        es = await d.list(followLinks: false).toList();
      } catch (_) {
        return;
      }
      for (final e in es) {
        final nome = e.path.split(Platform.pathSeparator).last.toLowerCase();
        if (e is File) {
          if (nome.endsWith('.fdb')) {
            try {
              final st = await e.stat();
              _achados.add(_Achado(e.path, st.size, st.modified));
              _refresh();
            } catch (_) {}
          }
        } else if (e is Directory) {
          if (_pular.contains(nome)) continue;
          await rec(e, prof + 1);
        }
      }
    }

    for (final r in raizes) {
      await rec(Directory(r), 0);
    }
    _achados.sort((a, b) => b.alterado.compareTo(a.alterado));
    _buscando = false;
    if (_db.text.trim().isEmpty && _achados.length == 1) {
      _db.text = _achados.first.caminho;
      _detectarGbak();
    }
    _refresh();
  }

  void _escolher(_Achado a) {
    _db.text = a.caminho;
    _teste = '';
    _detectarGbak();
    _refresh();
  }

  // ---------- testar conexao ----------
  Future<void> _testar() async {
    if (_testando) return;
    final db = _db.text.trim();
    if (db.isEmpty) {
      setState(() {
        _teste = 'Escolha o banco (.FDB) primeiro.';
        _testeOk = false;
      });
      return;
    }
    final gbak = _acharGbak();
    if (gbak == null) {
      setState(() {
        _teste = 'gbak nao encontrado. Informe o caminho dele abaixo.';
        _testeOk = false;
      });
      return;
    }
    setState(() {
      _testando = true;
      _teste = '';
    });
    final pasta = File(gbak).parent.path;
    final gstat =
        '$pasta${Platform.pathSeparator}${Platform.isWindows ? 'gstat.exe' : 'gstat'}';
    var host = _host.text.trim();
    if (host.isEmpty) host = 'localhost';
    final user = _user.text.trim().isEmpty ? 'SYSDBA' : _user.text.trim();
    final alvo = (db.contains(':') && db.length > 1 && db[1] != ':') ? db : '$host:$db';
    try {
      final exe = File(gstat).existsSync() ? gstat : null;
      if (exe == null) {
        _teste = 'gstat nao encontrado junto do gbak. Nao foi possivel testar.';
        _testeOk = false;
      } else {
        final r = await Process.run(
                exe, ['-h', '-user', user, '-password', _pass.text, alvo])
            .timeout(const Duration(seconds: 25));
        final saida = '${r.stdout}\n${r.stderr}';
        if (r.exitCode == 0 && saida.toLowerCase().contains('header')) {
          _teste = 'Conectou. Banco aberto com sucesso.';
          _testeOk = true;
        } else {
          final linha = saida
              .split('\n')
              .map((x) => x.trim())
              .firstWhere((x) => x.isNotEmpty, orElse: () => 'falhou');
          _teste = 'Nao conectou: $linha';
          _testeOk = false;
        }
      }
    } catch (e) {
      _teste = 'Nao foi possivel testar: $e';
      _testeOk = false;
    }
    _testando = false;
    _refresh();
  }

  Future<void> _salvar() async {
    if (_papel == 'servidor' && _db.text.trim().isEmpty) {
      setState(() => _aviso = 'Escolha o banco (arquivo .FDB) ou informe o caminho dele.');
      return;
    }
    setState(() {
      _salvando = true;
      _aviso = '';
    });
    await _s('levx-bk-role', _papel);
    await _s('levx-bk-db', _db.text.trim());
    await _s('levx-bk-host', _host.text.trim());
    await _s('levx-bk-user', _user.text.trim());
    await _s('levx-bk-pass', _pass.text);
    await _s('levx-bk-gbak', _gbak.text.trim());
    await _s('levx-bk-fbver', _fbVer);
    widget.onClose();
  }

  // ---------- widgets ----------
  Widget _campo(String rotulo, TextEditingController c,
      {String? dica, bool senha = false, ValueChanged<String>? onChanged}) {
    return TextField(
      controller: c,
      obscureText: senha && !_mostrarSenha,
      onChanged: onChanged,
      decoration: InputDecoration(
        labelText: rotulo,
        hintText: dica,
        isDense: true,
        border: const OutlineInputBorder(),
        suffixIcon: senha
            ? IconButton(
                icon: Icon(
                    _mostrarSenha ? Icons.visibility_off : Icons.visibility,
                    size: 18),
                onPressed: () => setState(() => _mostrarSenha = !_mostrarSenha),
              )
            : null,
      ),
    );
  }

  Widget _tipo(String valor, IconData icone, String titulo, String sub) {
    final sel = _papel == valor;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => setState(() => _papel = valor),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color: sel ? _roxo : Colors.grey.withOpacity(0.4),
                width: sel ? 1.8 : 1),
          ),
          child: Row(children: [
            Icon(icone, size: 20, color: sel ? _roxo : Colors.grey),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(titulo,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(sub,
                      style: const TextStyle(fontSize: 12, color: Colors.grey)),
                ],
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _linhaBanco(_Achado a) {
    final sel = _db.text.trim().toLowerCase() == a.caminho.toLowerCase();
    return InkWell(
      onTap: () => _escolher(a),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(children: [
          Icon(sel ? Icons.check_circle : Icons.radio_button_unchecked,
              size: 20, color: sel ? _verde : Colors.grey),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(a.caminho, overflow: TextOverflow.ellipsis),
                Text('${_tam(a.tamanho)} · alterado em ${_dia(a.alterado)}',
                    style: const TextStyle(fontSize: 12, color: Colors.grey)),
              ],
            ),
          ),
        ]),
      ),
    );
  }

  Widget _caixaGbak() {
    final ok = _gbakAchado.isNotEmpty;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: (ok ? _verde : Colors.orange).withOpacity(0.12),
        border: Border.all(color: (ok ? _verde : Colors.orange).withOpacity(0.5)),
      ),
      child: Row(children: [
        Icon(ok ? Icons.check_circle : Icons.warning_amber_rounded,
            size: 20, color: ok ? _verde : Colors.orange),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(ok ? 'gbak encontrado sozinho' : 'gbak nao encontrado',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(
                  ok
                      ? '$_gbakAchado${_fbVer.isEmpty ? '' : ' · Firebird $_fbVer'}'
                      : 'Informe abaixo o caminho do gbak.exe (pasta do Firebird).',
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                  overflow: TextOverflow.ellipsis),
            ],
          ),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = _g('levx-bk-status');
    final fiscalStatus = _g('levx-fx-status');
    final servidor = _papel == 'servidor';
    return SizedBox(
      width: 640,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              _tipo('terminal', Icons.desktop_windows_outlined, 'Terminal',
                  'Este PC nao tem o banco'),
              const SizedBox(width: 10),
              _tipo('servidor', Icons.storage_rounded, 'Servidor',
                  'O banco fica aqui e envia o backup'),
            ]),
            if (servidor) ...[
              const SizedBox(height: 16),
              Row(children: [
                const Text('Banco de dados (.FDB)',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(width: 10),
                if (_buscando)
                  const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                if (_buscando)
                  const Padding(
                    padding: EdgeInsets.only(left: 8),
                    child: Text('Procurando no computador...',
                        style: TextStyle(fontSize: 12, color: Colors.grey)),
                  ),
                const Spacer(),
                TextButton.icon(
                  onPressed: _buscando ? null : _buscar,
                  icon: const Icon(Icons.search, size: 16),
                  label: const Text('Procurar de novo'),
                ),
              ]),
              if (_achados.isNotEmpty)
                Container(
                  margin: const EdgeInsets.only(top: 6, bottom: 10),
                  constraints: const BoxConstraints(maxHeight: 170),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.grey.withOpacity(0.4)),
                  ),
                  child: ListView(
                    shrinkWrap: true,
                    children: _achados.map(_linhaBanco).toList(),
                  ),
                )
              else if (!_buscando)
                const Padding(
                  padding: EdgeInsets.only(top: 4, bottom: 8),
                  child: Text(
                      'Nenhum banco encontrado sozinho. Digite o caminho abaixo.',
                      style: TextStyle(fontSize: 12, color: Colors.grey)),
                ),
              _campo('Caminho do banco', _db,
                  dica: r'C:\Sistema\Dados\DADOS.FDB',
                  onChanged: (_) => _teste = ''),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: _campo('Usuario', _user)),
                const SizedBox(width: 12),
                Expanded(child: _campo('Senha do banco', _pass, senha: true)),
              ]),
              const SizedBox(height: 12),
              _campo('Servidor do banco (deixe vazio se for este PC)', _host,
                  dica: 'localhost'),
              const SizedBox(height: 12),
              _caixaGbak(),
              const SizedBox(height: 12),
              _campo('Caminho do gbak.exe (so se nao foi achado)', _gbak,
                  onChanged: (_) => _detectarGbak()),
              const SizedBox(height: 12),
              Row(children: [
                OutlinedButton.icon(
                  onPressed: _testando ? null : _testar,
                  icon: _testando
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.power_outlined, size: 18),
                  label: const Text('Testar conexao'),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(_teste,
                      style: TextStyle(
                          fontSize: 13, color: _testeOk ? _verde : Colors.red)),
                ),
              ]),
              const SizedBox(height: 6),
              const Text('A senha fica guardada neste computador.',
                  style: TextStyle(fontSize: 11, color: Colors.grey)),
            ],
            if (status.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text('Ultimo backup: $status',
                    style: const TextStyle(fontSize: 12)),
              ),
            if (servidor && fiscalStatus.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('Envio fiscal: $fiscalStatus',
                    style: TextStyle(
                        fontSize: 12,
                        color: fiscalStatus.startsWith('Falhou')
                            ? Colors.red
                            : _verde)),
              ),
            if (_aviso.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_aviso, style: const TextStyle(color: Colors.red)),
              ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                    onPressed: widget.onClose, child: const Text('Cancelar')),
                const SizedBox(width: 8),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                      backgroundColor: _roxo, foregroundColor: Colors.white),
                  onPressed: _salvando ? null : _salvar,
                  child: const Text('Salvar'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
