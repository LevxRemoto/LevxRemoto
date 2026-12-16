// LevxRemoto: formulario de atendimento mostrado ao fechar a sessao remota.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:http/http.dart' as http;

import '../../common.dart';
import 'levx_tecnico_page.dart';

const _roxo = Color(0xFF910EE2);

final Map<String, DateTime> _levxInicio = {};

/// Id do ultimo video enviado ao painel, por computador (liga o atendimento ao video).
final Map<String, String> levxGravacaoPorId = {};

void levxMarcaInicio(String id) {
  _levxInicio.putIfAbsent(id, () => DateTime.now());
}

/// Retorna true se o tecnico escolheu "Voltar a sessao" (nao fechar).
/// Se nao houver login do tecnico ou o painel nao responder, retorna false
/// e a sessao fecha normalmente.
Future<bool> levxFormularioAoFechar(FFI ffi) async {
  final token = levxGetToken();
  if (token.isEmpty) return false;
  Map<String, dynamic> form;
  try {
    final r = await http.get(Uri.parse('$kLevxPainel/api/v1/form'),
        headers: {'Authorization': 'Bearer $token'}).timeout(
        const Duration(seconds: 6));
    if (r.statusCode != 200) return false;
    form = jsonDecode(r.body) as Map<String, dynamic>;
  } catch (_) {
    return false;
  }
  final done = Completer<bool>();
  void fim(bool cancelou) {
    if (!done.isCompleted) done.complete(cancelou);
  }

  String nome = '';
  try {
    nome = ffi.ffiModel.pi.hostname;
  } catch (_) {}
  final id = ffi.id;
  final ini = _levxInicio[id] ?? DateTime.now();
  ffi.dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
      title: const Text('Atendimento encerrado'),
      content: _FormBody(
        form: form,
        token: token,
        rid: id,
        pc: nome,
        inicio: ini,
        recId: levxGravacaoPorId[id] ?? '',
        terminar: (cancelou) {
          close();
          if (!cancelou) _levxInicio.remove(id);
          fim(cancelou);
        },
      ),
      contentBoxConstraints: const BoxConstraints(maxWidth: 480),
      onCancel: () {
        close();
        fim(true);
      },
    );
  }, tag: 'levx-form-atendimento');
  return done.future;
}

class _FormBody extends StatefulWidget {
  final Map<String, dynamic> form;
  final String token, rid, pc, recId;
  final DateTime inicio;
  final void Function(bool cancelou) terminar;
  const _FormBody(
      {required this.form,
      required this.token,
      required this.rid,
      required this.pc,
      required this.inicio,
      required this.recId,
      required this.terminar});
  @override
  State<_FormBody> createState() => _FormBodyState();
}

class _FormBodyState extends State<_FormBody> {
  String? _cat, _sub;
  final Map<String, TextEditingController> _txt = {};
  final Map<String, String?> _sel = {};
  String _erro = '';
  bool _enviando = false;
  bool _falhaRede = false;

  List get _cats => (widget.form['cats'] as List?) ?? [];
  List get _campos => (widget.form['fields'] as List?) ?? [];
  bool get _later => widget.form['later'] == true;

  List<String> get _subs {
    for (final c in _cats) {
      if (c['n'] == _cat) {
        return ((c['s'] as List?) ?? []).map((e) => e.toString()).toList();
      }
    }
    return [];
  }

  TextEditingController _ctl(String k) =>
      _txt.putIfAbsent(k, () => TextEditingController());

  @override
  void dispose() {
    for (final c in _txt.values) {
      c.dispose();
    }
    super.dispose();
  }

  Widget _drop(String rotulo, List<String> itens, String? valor,
      void Function(String?) mudou) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 4),
          child: Text(rotulo,
              style: const TextStyle(fontWeight: FontWeight.w600))),
      InputDecorator(
        decoration: const InputDecoration(
            isDense: true, border: OutlineInputBorder()),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            isExpanded: true,
            isDense: true,
            value: valor,
            hint: const Text('Selecione...'),
            items: itens
                .map((e) => DropdownMenuItem<String>(value: e, child: Text(e)))
                .toList(),
            onChanged: _enviando ? null : mudou,
          ),
        ),
      ),
    ]);
  }

  Widget _campo(Map c) {
    final l = c['l'].toString();
    final t = c['t'].toString();
    final obrig = c['r'] == true;
    final rotulo = obrig ? '$l *' : l;
    if (t == 'select' || t == 'check') {
      final itens = t == 'check'
          ? ['Sim', 'Não']
          : ((c['o'] as List?) ?? []).map((e) => e.toString()).toList();
      return _drop(rotulo, itens, _sel[l], (v) => setState(() => _sel[l] = v));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 4),
          child:
              Text(rotulo, style: const TextStyle(fontWeight: FontWeight.w600))),
      TextField(
        controller: _ctl(l),
        enabled: !_enviando,
        maxLines: t == 'long' ? 4 : 1,
        keyboardType: t == 'num' ? TextInputType.number : TextInputType.text,
        decoration: const InputDecoration(
            isDense: true, border: OutlineInputBorder()),
      ),
    ]);
  }

  Future<void> _enviar(bool pendente) async {
    if (!pendente) {
      if (_cat == null) {
        setState(() => _erro = 'Escolha a categoria.');
        return;
      }
      if (_subs.isNotEmpty && _sub == null) {
        setState(() => _erro = 'Escolha a subcategoria.');
        return;
      }
      for (final c in _campos) {
        final l = c['l'].toString();
        final t = c['t'].toString();
        final v = (t == 'select' || t == 'check')
            ? (_sel[l] ?? '')
            : _ctl(l).text.trim();
        if (c['r'] == true && v.isEmpty) {
          setState(() => _erro = 'Preencha: $l');
          return;
        }
      }
    }
    final vals = <String, String>{};
    for (final c in _campos) {
      final l = c['l'].toString();
      final t = c['t'].toString();
      vals[l] = (t == 'select' || t == 'check')
          ? (_sel[l] ?? '')
          : _ctl(l).text.trim();
    }
    setState(() {
      _enviando = true;
      _erro = '';
      _falhaRede = false;
    });
    try {
      final r = await http
          .post(Uri.parse('$kLevxPainel/api/v1/atendimentos'),
              headers: {
                'Authorization': 'Bearer ${widget.token}',
                'Content-Type': 'application/json'
              },
              body: jsonEncode({
                'rid': widget.rid,
                'pc': widget.pc,
                'started': widget.inicio.millisecondsSinceEpoch ~/ 1000,
                'dur': DateTime.now().difference(widget.inicio).inSeconds,
                'status': pendente ? 'Pendente' : 'Concluído',
                'cat': pendente ? '' : _cat,
                'sub': pendente ? '' : (_sub ?? ''),
                'vals': vals,
                'rec_id': widget.recId,
              }))
          .timeout(const Duration(seconds: 20));
      if (r.statusCode == 200) {
        widget.terminar(false);
        return;
      }
      String m = 'O painel recusou (${r.statusCode}).';
      try {
        m = (jsonDecode(r.body)['error'] ?? m).toString();
      } catch (_) {}
      if (mounted) {
        setState(() {
          _enviando = false;
          _erro = m;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _enviando = false;
          _falhaRede = true;
          _erro = 'Sem conexão com o painel. Tente de novo.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final subs = _subs;
    final dur = DateTime.now().difference(widget.inicio);
    final dt = '${dur.inHours.toString().padLeft(2, '0')}:'
        '${(dur.inMinutes % 60).toString().padLeft(2, '0')}:'
        '${(dur.inSeconds % 60).toString().padLeft(2, '0')}';
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${widget.pc.isEmpty ? widget.rid : widget.pc} · duração $dt'),
          _drop('Categoria *', _cats.map((e) => e['n'].toString()).toList(),
              _cat, (v) => setState(() {
                    _cat = v;
                    _sub = null;
                  })),
          if (subs.isNotEmpty)
            _drop('Subcategoria *', subs, _sub, (v) => setState(() => _sub = v)),
          ..._campos.map((c) => _campo(c as Map)),
          if (_erro.isNotEmpty)
            Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(_erro, style: const TextStyle(color: Colors.red))),
          const SizedBox(height: 14),
          Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.end, children: [
            TextButton(
                onPressed: _enviando ? null : () => widget.terminar(true),
                child: const Text('Voltar à sessão')),
            if (_falhaRede)
              TextButton(
                  onPressed: () => widget.terminar(false),
                  child: const Text('Fechar sem salvar')),
            if (_later)
              TextButton(
                  onPressed: _enviando ? null : () => _enviar(true),
                  child: const Text('Preencher depois')),
            ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _roxo),
                onPressed: _enviando ? null : () => _enviar(false),
                child: Text(_enviando ? 'Salvando...' : 'Salvar atendimento',
                    style: const TextStyle(color: Colors.white))),
          ]),
        ],
      ),
    );
  }
}
