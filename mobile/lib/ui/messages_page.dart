import 'package:flutter/material.dart';

import '../core/vehicle.dart';
import 'theme.dart';
import 'widgets.dart';

const _sevName = ['EMERG', 'ALERT', 'CRIT', 'ERROR', 'WARN', 'NOTICE', 'INFO', 'DEBUG'];

Color _sevColor(int s) => s <= 3 ? C.danger : (s == 4 ? C.warn : (s <= 6 ? C.text : C.faint));

class MessagesPage extends StatelessWidget {
  final Vehicle v;
  const MessagesPage(this.v, {super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Messages'),
        actions: [
          IconButton(
            tooltip: 'Clear',
            onPressed: () {
              v.messages.clear();
              (context as Element).markNeedsBuild();
            },
            icon: const Icon(Icons.delete_sweep_outlined),
          ),
        ],
      ),
      body: VehicleBuilder(
        v: v,
        builder: (context) {
          final list = v.messages.reversed.toList();
          if (list.isEmpty) {
            return const Center(child: Text('No messages yet', style: TextStyle(color: C.faint)));
          }
          return ListView.separated(
            itemCount: list.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, i) {
              final m = list[i];
              final t = m.time;
              final ts = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:'
                  '${t.second.toString().padLeft(2, '0')}';
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(ts, style: mono.copyWith(color: C.faint, fontSize: 12)),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 52,
                    child: Text(m.severity < _sevName.length ? _sevName[m.severity] : '${m.severity}',
                        style: TextStyle(color: _sevColor(m.severity), fontSize: 11, fontWeight: FontWeight.w700)),
                  ),
                  Expanded(child: Text(m.text, style: TextStyle(color: _sevColor(m.severity) == C.faint ? C.faint : C.text))),
                ]),
              );
            },
          );
        },
      ),
    );
  }
}
