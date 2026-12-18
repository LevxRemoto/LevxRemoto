// LevxRemoto Técnico: login no painel e lista de computadores com conexão em um clique.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../common.dart';
import '../../models/platform_model.dart';
import 'levx_detalhes.dart';

const String kLevxPainel = 'https://painel.remotosuite.com';
const Color _kRoxo = Color(0xFF910EE2);
const Color _kFundo = Color(0xFF15053E);
const Color _kCartao = Color(0xFF1F0D52);
const Color _kBorda = Color(0xFF2E1A66);
const Color _kTextoSuave = Color(0xFFB9AEDB);

class LevxTecnicoPage extends StatefulWidget {
  const LevxTecnicoPage({Key? key}) : super(key: key);

  @override
  State<LevxTecnicoPage> createState() => _LevxTecnicoPageState();
}

class _Pc {
  final String rid;
  final String name;
  final String client;
  final String group;
  final bool online;
  final int thumb; // instante da miniatura (0 = sem imagem)
  _Pc(this.rid, this.name, this.client, this.group, this.online, [this.thumb = 0]);
}

/// Token do tecnico logado: guardado na configuracao local para que as janelas
/// de sessao (outro processo de tela) tambem enxerguem.
String levxGetToken() => bind.mainGetLocalOption(key: 'levx-token');
void levxSetToken(String t) {
  bind.mainSetLocalOption(key: 'levx-token', value: t);
}

class _LevxTecnicoPageState extends State<LevxTecnicoPage> {
  final _email = TextEditingController();
  final _senha = TextEditingController();
  final _busca = TextEditingController();
  String? _token;
  String _nome = '';
  String _erro = '';
  bool _carregando = false;
  String? _conectando;
  List<_Pc> _pcs = [];
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    _email.dispose();
    _senha.dispose();
    _busca.dispose();
    super.dispose();
  }

  Map<String, String> get _cab => {
        'Content-Type': 'application/json',
        if (_token != null) 'Authorization': 'Bearer $_token',
      };

  String _msgErro(http.Response r) {
    try {
      final j = jsonDecode(r.body);
      if (j is Map && j['error'] != null) return j['error'].toString();
    } catch (_) {}
    return 'Erro ${r.statusCode}';
  }

  Future<void> _entrar() async {
    if (_carregando) return;
    setState(() {
      _carregando = true;
      _erro = '';
    });
    try {
      final r = await http
          .post(Uri.parse('$kLevxPainel/api/v1/login'),
              headers: _cab,
              body: jsonEncode(
                  {'email': _email.text.trim(), 'senha': _senha.text}))
          .timeout(const Duration(seconds: 20));
      if (r.statusCode == 200) {
        final j = jsonDecode(r.body);
        _token = j['token'].toString();
        levxSetToken(_token!);
        _nome = (j['name'] ?? '').toString();
        _senha.clear();
        await _atualizar();
        _timer?.cancel();
        _timer = Timer.periodic(const Duration(seconds: 15), (_) => _atualizar());
      } else {
        _erro = _msgErro(r);
      }
    } catch (_) {
      _erro = 'Não foi possível falar com o painel. Verifique a internet.';
    }
    if (mounted) setState(() => _carregando = false);
  }

  Future<void> _atualizar() async {
    if (_token == null) return;
    try {
      final r = await http
          .get(Uri.parse('$kLevxPainel/api/v1/computers'), headers: _cab)
          .timeout(const Duration(seconds: 20));
      if (r.statusCode == 401) {
        _sair(msg: 'Sua sessão expirou. Entre de novo.');
        return;
      }
      if (r.statusCode == 200) {
        final lista = (jsonDecode(r.body) as List)
            .map((e) => _Pc(
                  (e['rid'] ?? '').toString(),
                  (e['name'] ?? '').toString(),
                  (e['client'] ?? '').toString(),
                  (e['group'] ?? '').toString(),
                  e['online'] == true,
                  int.tryParse('${e['thumb'] ?? 0}') ?? 0,
                ))
            .toList();
        lista.sort((a, b) {
          if (a.online != b.online) return a.online ? -1 : 1;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
        if (mounted) setState(() => _pcs = lista);
      }
    } catch (_) {}
  }

  void _sair({String msg = ''}) {
    _timer?.cancel();
    if (!mounted) return;
    levxSetToken('');
    setState(() {
      _token = null;
      _pcs = [];
      _erro = msg;
    });
  }

  String _fmtId(String id) {
    final s = id.replaceAll(' ', '');
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write(' ');
      b.write(s[i]);
    }
    return b.toString();
  }

  Future<void> _conectar(_Pc pc) async {
    if (_conectando != null) return;
    setState(() {
      _conectando = pc.rid;
      _erro = '';
    });
    try {
      final r = await http
          .post(Uri.parse('$kLevxPainel/api/v1/connect'),
              headers: _cab, body: jsonEncode({'rid': pc.rid}))
          .timeout(const Duration(seconds: 20));
      if (r.statusCode == 200) {
        final j = jsonDecode(r.body);
        final senha = (j['password'] ?? '').toString();
        if (mounted) {
          await connect(context, pc.rid,
              password: senha.isEmpty ? null : senha);
        }
      } else if (r.statusCode == 401) {
        _sair(msg: 'Sua sessão expirou. Entre de novo.');
      } else {
        _aviso(_msgErro(r));
      }
    } catch (_) {
      _aviso('Não foi possível falar com o painel.');
    }
    if (mounted) setState(() => _conectando = null);
  }

  void _aviso(String t) {
    if (!mounted) return;
    setState(() => _erro = t);
  }

  InputDecoration _campo(String rotulo) => InputDecoration(
        labelText: rotulo,
        labelStyle: const TextStyle(color: _kTextoSuave),
        filled: true,
        fillColor: _kCartao,
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: _kBorda)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: _kBorda)),
      );

  Widget _login() {
    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('LevxRemoto Técnico',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: 24,
                      fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Text('Entre com o e-mail e a senha do painel',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: _kTextoSuave, fontSize: 13)),
              const SizedBox(height: 22),
              TextField(
                  controller: _email,
                  style: const TextStyle(color: Colors.white),
                  decoration: _campo('E-mail')),
              const SizedBox(height: 12),
              TextField(
                  controller: _senha,
                  obscureText: true,
                  style: const TextStyle(color: Colors.white),
                  onSubmitted: (_) => _entrar(),
                  decoration: _campo('Senha')),
              if (_erro.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(_erro,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Color(0xFFFF8A8A))),
              ],
              const SizedBox(height: 18),
              SizedBox(
                height: 46,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                      backgroundColor: _kRoxo,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8))),
                  onPressed: _carregando ? null : _entrar,
                  child: Text(_carregando ? 'Entrando...' : 'Entrar'),
                ),
              ),
              const SizedBox(height: 10),
              const Text('Servidor: remotosuite.com',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: _kTextoSuave, fontSize: 12)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cartaoPc(_Pc pc) {
    final ocupado = _conectando == pc.rid;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () {
        if (_token == null) return;
        Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => LevxDetalhesPage(
                rid: pc.rid,
                nome: pc.name,
                token: _token!,
                conectar: () => _conectar(pc))));
      },
      child: Container(
      decoration: BoxDecoration(
          color: _kCartao,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: _kBorda)),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          LevxMiniatura(
              rid: pc.rid,
              token: _token ?? '',
              versao: pc.thumb,
              largura: 112,
              online: pc.online),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(children: [
                  Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: pc.online
                              ? const Color(0xFF4ADE80)
                              : const Color(0xFF8B82A8))),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(pc.name.isEmpty ? _fmtId(pc.rid) : pc.name,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w500)),
                  ),
                ]),
                const SizedBox(height: 2),
                Text(
                    [pc.client, _fmtId(pc.rid)]
                        .where((e) => e.isNotEmpty)
                        .join(' · '),
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _kTextoSuave, fontSize: 12.5)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (pc.online)
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor: _kRoxo,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8))),
              onPressed: _conectando != null ? null : () => _conectar(pc),
              child: Text(ocupado ? 'Conectando...' : 'Conectar'),
            )
          else
            const Text('Offline',
                style: TextStyle(color: Color(0xFF8B82A8), fontSize: 13)),
        ],
      ),
    ));
  }

  Widget _lista() {
    final q = _busca.text.trim().toLowerCase();
    final filtrados = _pcs
        .where((p) =>
            q.isEmpty ||
            p.name.toLowerCase().contains(q) ||
            p.client.toLowerCase().contains(q) ||
            p.rid.contains(q.replaceAll(' ', '')))
        .toList();
    final online = _pcs.where((p) => p.online).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(
              child: Text(
                  'Olá${_nome.isEmpty ? '' : ', ${_nome.split(' ').first}'}  ·  $online online',
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w600)),
            ),
            IconButton(
                tooltip: 'Atualizar',
                onPressed: _atualizar,
                icon: const Icon(Icons.refresh, color: _kTextoSuave)),
            TextButton(
                onPressed: _sair,
                child: const Text('Sair',
                    style: TextStyle(color: _kTextoSuave))),
          ]),
          if (_erro.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(_erro,
                  style: const TextStyle(color: Color(0xFFFF8A8A))),
            ),
          const SizedBox(height: 10),
          TextField(
            controller: _busca,
            onChanged: (_) => setState(() {}),
            style: const TextStyle(color: Colors.white),
            decoration:
                _campo('Buscar por nome, cliente ou ID').copyWith(
                    prefixIcon:
                        const Icon(Icons.search, color: _kTextoSuave)),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: filtrados.isEmpty
                ? const Center(
                    child: Text('Nenhum computador liberado para você.',
                        style: TextStyle(color: _kTextoSuave)))
                : ListView.separated(
                    itemCount: filtrados.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, i) => _cartaoPc(filtrados[i]),
                  ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: _kFundo,
      child: _token == null ? _login() : _lista(),
    );
  }
}


/// Tela inicial do aplicativo Android (celular do tecnico).
class LevxMobileHome extends StatelessWidget {
  const LevxMobileHome({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: _kFundo,
      body: SafeArea(child: LevxTecnicoPage()),
    );
  }
}
