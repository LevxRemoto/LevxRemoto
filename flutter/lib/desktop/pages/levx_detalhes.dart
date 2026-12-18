// LevxRemoto: detalhes do computador (miniatura, acoes, sistema, dispositivos, software, comentario).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

const _dRoxo = Color(0xFF910EE2);
const _dFundo = Color(0xFF15053E);
const _dCartao = Color(0xFF1F0D52);
const _dBorda = Color(0xFF2E1A66);
const _dSuave = Color(0xFFB9AEDB);
const _dPainel = 'https://painel.remotosuite.com';

/// Miniatura da tela (400 px, atualizada pelo agente a cada 5 min). Offline/sem imagem = tela preta.
class LevxMiniatura extends StatelessWidget {
  final String rid;
  final String token;
  final int versao; // muda quando chega uma imagem nova
  final double largura;
  final bool online;
  const LevxMiniatura(
      {Key? key,
      required this.rid,
      required this.token,
      required this.versao,
      required this.largura,
      required this.online})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final alt = largura * 9 / 16;
    Widget preto(String t) => Container(
          width: largura,
          height: alt,
          color: Colors.black,
          alignment: Alignment.center,
          child: Text(t,
              style: const TextStyle(color: Color(0xFF6B6296), fontSize: 11)),
        );
    if (!online || versao <= 0) return preto(online ? '' : 'Offline');
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Image.network(
        '$_dPainel/api/v1/pc/$rid/thumb?t=$versao',
        headers: {'Authorization': 'Bearer $token'},
        width: largura,
        height: alt,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => preto(''),
      ),
    );
  }
}

class LevxDetalhesPage extends StatefulWidget {
  final String rid;
  final String nome;
  final String token;
  final Future<void> Function() conectar;
  const LevxDetalhesPage(
      {Key? key,
      required this.rid,
      required this.nome,
      required this.token,
      required this.conectar})
      : super(key: key);

  @override
  State<LevxDetalhesPage> createState() => _LevxDetalhesPageState();
}

class _LevxDetalhesPageState extends State<LevxDetalhesPage> {
  Map<String, dynamic>? _d;
  String _erro = '';
  Timer? _timer;
  int _thumbV = 0;
  int _ciclo = 0;
  final _coment = TextEditingController();
  bool _comentEditado = false;
  final _busca = TextEditingController();
  String _msg = '';

  Map<String, String> get _cab => {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer ${widget.token}',
      };

  @override
  void initState() {
    super.initState();
    _carregar();
    _timer = Timer.periodic(const Duration(seconds: 20), (_) {
      _ciclo++;
      _carregar();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _coment.dispose();
    _busca.dispose();
    super.dispose();
  }

  Future<void> _carregar() async {
    try {
      final r = await http
          .get(Uri.parse('$_dPainel/api/v1/pc/${widget.rid}'), headers: _cab)
          .timeout(const Duration(seconds: 20));
      if (r.statusCode == 200) {
        final j = jsonDecode(r.body) as Map<String, dynamic>;
        if (!mounted) return;
        setState(() {
          _d = j;
          _erro = '';
          // a miniatura so muda a cada ~5 min: atualiza a cada 3 ciclos de 20 s
          if (_thumbV == 0 || _ciclo % 15 == 0) {
            _thumbV = DateTime.now().millisecondsSinceEpoch ~/ 1000;
          }
          if (!_comentEditado) _coment.text = (j['comment'] ?? '').toString();
        });
      } else {
        if (mounted) setState(() => _erro = 'Erro ${r.statusCode} ao carregar.');
      }
    } catch (_) {
      if (mounted) setState(() => _erro = 'Não foi possível falar com o painel.');
    }
  }

  bool get _online => _d?['online'] == true;
  bool get _podeCmd => _d?['can_cmd'] == true;
  bool get _podeEditar => _d?['can_edit'] == true;
  Map<String, dynamic> get _info =>
      (_d?['info'] is Map) ? Map<String, dynamic>.from(_d!['info']) : {};

  Future<void> _comando(String cmd, String titulo) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(titulo),
        content: Text(cmd == 'restart'
            ? 'O computador será reiniciado em cerca de 15 segundos. Quem estiver usando perde o que não foi salvo. Continuar?'
            : 'A sessão do Windows do cliente será bloqueada. Continuar?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Confirmar')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final r = await http
          .post(Uri.parse('$_dPainel/api/v1/pc/${widget.rid}/cmd'),
              headers: _cab, body: jsonEncode({'cmd': cmd}))
          .timeout(const Duration(seconds: 20));
      String t = 'Comando enviado. O computador executa em até 30 segundos.';
      if (r.statusCode != 200) {
        try {
          t = (jsonDecode(r.body)['error'] ?? 'Erro ${r.statusCode}').toString();
        } catch (_) {
          t = 'Erro ${r.statusCode}';
        }
      }
      if (mounted) setState(() => _msg = t);
    } catch (_) {
      if (mounted) setState(() => _msg = 'Não foi possível falar com o painel.');
    }
  }

  Future<void> _salvarComentario() async {
    try {
      final r = await http
          .post(Uri.parse('$_dPainel/api/v1/pc/${widget.rid}/comment'),
              headers: _cab, body: jsonEncode({'text': _coment.text}))
          .timeout(const Duration(seconds: 20));
      if (mounted) {
        setState(() {
          _msg = r.statusCode == 200 ? 'Comentário salvo.' : 'Erro ${r.statusCode} ao salvar.';
          if (r.statusCode == 200) _comentEditado = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _msg = 'Não foi possível falar com o painel.');
    }
  }

  Widget _linha(String k, String v) {
    if (v.trim().isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
            width: 150,
            child: Text(k, style: const TextStyle(color: _dSuave, fontSize: 13.5))),
        Expanded(
            child: SelectableText(v,
                style: const TextStyle(color: Colors.white, fontSize: 13.5))),
      ]),
    );
  }

  String _lista(dynamic v) =>
      (v is List) ? v.map((e) => e.toString()).where((e) => e.isNotEmpty).join('\n') : '';

  Widget _caixa(List<Widget> filhos) => SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
              color: _dCartao,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: _dBorda)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: filhos),
        ),
      );

  Widget _semInfo() => const Padding(
        padding: EdgeInsets.all(20),
        child: Text(
            'Este computador ainda não enviou as informações. Elas chegam alguns minutos depois que o agente liga (e depois a cada 6 horas).',
            style: TextStyle(color: _dSuave)),
      );

  Widget _abaAcoes() {
    final btn = (String t, IconData i, VoidCallback? f) => ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
              backgroundColor: _dRoxo,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
          onPressed: f,
          icon: Icon(i, size: 20),
          label: Text(t),
        );
    return _caixa([
      Wrap(spacing: 12, runSpacing: 12, children: [
        btn('Conectar (tela remota)', Icons.desktop_windows_outlined,
            _online ? () => widget.conectar() : null),
        if (_podeCmd) btn('Bloquear tela', Icons.lock_outline,
            _online ? () => _comando('lock', 'Bloquear tela') : null),
        if (_podeCmd) btn('Reiniciar', Icons.restart_alt,
            _online ? () => _comando('restart', 'Reiniciar computador') : null),
      ]),
      if (!_online)
        const Padding(
            padding: EdgeInsets.only(top: 12),
            child: Text('O computador está offline: as ações ficam disponíveis quando ele voltar.',
                style: TextStyle(color: _dSuave))),
      if (_msg.isNotEmpty)
        Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_msg, style: const TextStyle(color: Color(0xFF4ADE80)))),
    ]);
  }

  Widget _abaSistema() {
    final i = _info;
    if (i.isEmpty) return _caixa([_semInfo()]);
    return _caixa([
      _linha('Sistema', (i['os'] ?? '').toString()),
      _linha('Arquitetura', (i['arch'] ?? '').toString()),
      _linha('Usuário', (i['user'] ?? '').toString()),
      _linha('Computador', (i['pc'] ?? '').toString()),
      _linha('Grupo / domínio', (i['grupo'] ?? '').toString()),
      _linha('Modelo', (i['modelo'] ?? '').toString()),
      _linha('Processador', (i['cpu'] ?? '').toString()),
      _linha('Memória', (i['ram'] ?? '').toString()),
      _linha('BIOS', (i['bios'] ?? '').toString()),
      _linha('Vídeo', _lista(i['gpu'])),
      _linha('IP local', _lista(i['ips'])),
      _linha('IP público', (_d?['ip'] ?? '').toString()),
    ]);
  }

  Widget _abaDispositivos() {
    final i = _info;
    if (i.isEmpty) return _caixa([_semInfo()]);
    return _caixa([
      _linha('Discos', _lista(i['discos'])),
      _linha('Volumes', _lista(i['volumes'])),
      _linha('Redes', _lista(i['redes'])),
    ]);
  }

  Widget _abaSoftware() {
    final sw = (_info['sw'] is List) ? List.from(_info['sw']) : [];
    if (sw.isEmpty) return _caixa([_semInfo()]);
    final q = _busca.text.trim().toLowerCase();
    final f = sw.where((e) => q.isEmpty || (e['n'] ?? '').toString().toLowerCase().contains(q)).toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: TextField(
          controller: _busca,
          onChanged: (_) => setState(() {}),
          style: const TextStyle(color: Colors.white),
          decoration: InputDecoration(
            hintText: 'Buscar programa (${sw.length} instalados)',
            hintStyle: const TextStyle(color: _dSuave),
            prefixIcon: const Icon(Icons.search, color: _dSuave),
            filled: true,
            fillColor: _dCartao,
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: const BorderSide(color: _dBorda)),
          ),
        ),
      ),
      Expanded(
        child: ListView.builder(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          itemCount: f.length,
          itemBuilder: (_, k) {
            final e = f[k];
            return ListTile(
              dense: true,
              title: Text((e['n'] ?? '').toString(), style: const TextStyle(color: Colors.white)),
              subtitle: Text(
                  [(e['v'] ?? '').toString(), (e['p'] ?? '').toString()]
                      .where((x) => x.isNotEmpty)
                      .join(' · '),
                  style: const TextStyle(color: _dSuave, fontSize: 12)),
            );
          },
        ),
      ),
    ]);
  }

  Widget _abaComentario() => _caixa([
        TextField(
          controller: _coment,
          enabled: _podeEditar,
          maxLines: 6,
          maxLength: 500,
          onChanged: (_) => _comentEditado = true,
          style: const TextStyle(color: Colors.white),
          decoration: InputDecoration(
            hintText: 'Anotações sobre este computador',
            hintStyle: const TextStyle(color: _dSuave),
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: const BorderSide(color: _dBorda)),
          ),
        ),
        if (_podeEditar)
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: _dRoxo, foregroundColor: Colors.white),
            onPressed: _salvarComentario,
            child: const Text('Salvar comentário'),
          )
        else
          const Text('Você não tem permissão para editar.', style: TextStyle(color: _dSuave)),
        if (_msg.isNotEmpty)
          Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_msg, style: const TextStyle(color: Color(0xFF4ADE80)))),
      ]);

  @override
  Widget build(BuildContext context) {
    final nome = (_d?['name'] ?? widget.nome).toString();
    return DefaultTabController(
      length: 5,
      child: Scaffold(
        backgroundColor: _dFundo,
        appBar: AppBar(
          backgroundColor: _dCartao,
          foregroundColor: Colors.white,
          title: Text(nome.isEmpty ? widget.rid : nome),
          bottom: const TabBar(
            isScrollable: true,
            indicatorColor: _dRoxo,
            labelColor: Colors.white,
            unselectedLabelColor: _dSuave,
            tabs: [
              Tab(text: 'Ações'),
              Tab(text: 'Sistema'),
              Tab(text: 'Dispositivos'),
              Tab(text: 'Software'),
              Tab(text: 'Comentário'),
            ],
          ),
        ),
        body: _d == null
            ? Center(
                child: _erro.isEmpty
                    ? const CircularProgressIndicator(color: _dRoxo)
                    : Text(_erro, style: const TextStyle(color: Colors.orange)))
            : Column(children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Row(children: [
                    LevxMiniatura(
                        rid: widget.rid,
                        token: widget.token,
                        versao: _thumbV,
                        largura: 240,
                        online: _online),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(nome, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 4),
                        Text((_d?['client'] ?? '').toString(), style: const TextStyle(color: _dSuave)),
                        const SizedBox(height: 4),
                        Text(_online ? 'Online' : 'Offline',
                            style: TextStyle(color: _online ? const Color(0xFF4ADE80) : const Color(0xFF8B82A8))),
                      ]),
                    ),
                  ]),
                ),
                Expanded(
                  child: TabBarView(children: [
                    _abaAcoes(),
                    _abaSistema(),
                    _abaDispositivos(),
                    _abaSoftware(),
                    _abaComentario(),
                  ]),
                ),
              ]),
      ),
    );
  }
}
