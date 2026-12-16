// LevxRemoto Cliente: tela "Backup" (computador Terminal ou Servidor do banco Firebird).
import 'package:flutter/material.dart';
import 'package:flutter_hbb/models/platform_model.dart';

import '../../common.dart';

const _roxo = Color(0xFF910EE2);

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

void levxAbrirBackup() {
  gFFI.dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
      title: const Text('Backup do banco de dados'),
      content: _BackupForm(onClose: close),
      contentBoxConstraints: const BoxConstraints(maxWidth: 460),
    );
  });
}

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
  String _aviso = '';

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
  }

  @override
  void dispose() {
    _db.dispose();
    _host.dispose();
    _user.dispose();
    _pass.dispose();
    _gbak.dispose();
    super.dispose();
  }

  Future<void> _salvar() async {
    if (_papel == 'servidor' && _db.text.trim().isEmpty) {
      setState(() => _aviso = 'Informe o caminho do banco (arquivo .FDB).');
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
    widget.onClose();
  }

  Widget _campo(String rotulo, TextEditingController c,
      {String? dica, bool senha = false}) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: TextField(
        controller: c,
        obscureText: senha && !_mostrarSenha,
        decoration: InputDecoration(
          labelText: rotulo,
          hintText: dica,
          isDense: true,
          border: const OutlineInputBorder(),
          suffixIcon: senha
              ? IconButton(
                  icon: Icon(_mostrarSenha ? Icons.visibility_off : Icons.visibility,
                      size: 18),
                  onPressed: () => setState(() => _mostrarSenha = !_mostrarSenha),
                )
              : null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = _g('levx-bk-status');
    final servidor = _papel == 'servidor';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
            'Terminal: este computador nao tem o banco. Servidor: o banco fica aqui e o backup e enviado ao painel, nos dias e horarios que voce definir la.',
            style: TextStyle(fontSize: 12, color: Colors.grey)),
        const SizedBox(height: 6),
        RadioListTile<String>(
          dense: true,
          contentPadding: EdgeInsets.zero,
          value: 'terminal',
          groupValue: _papel,
          activeColor: _roxo,
          title: const Text('Terminal (sem banco de dados)'),
          onChanged: (v) => setState(() => _papel = v!),
        ),
        RadioListTile<String>(
          dense: true,
          contentPadding: EdgeInsets.zero,
          value: 'servidor',
          groupValue: _papel,
          activeColor: _roxo,
          title: const Text('Servidor (envia o banco Firebird)'),
          onChanged: (v) => setState(() => _papel = v!),
        ),
        if (servidor) ...[
          _campo('Caminho do banco', _db, dica: r'C:\Sistema\Dados\DADOS.FDB'),
          _campo('Servidor do banco', _host, dica: 'localhost'),
          _campo('Usuario', _user),
          _campo('Senha do banco', _pass, senha: true),
          _campo('Caminho do gbak.exe (deixe vazio para achar sozinho)', _gbak),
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
        if (_aviso.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_aviso, style: const TextStyle(color: Colors.red)),
          ),
        const SizedBox(height: 14),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(onPressed: widget.onClose, child: const Text('Cancelar')),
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
    );
  }
}
