import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'flasher_controller.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.controller});
  final FlasherController controller;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _logScroll = ScrollController();

  FlasherController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.addListener(_onChange);
  }

  @override
  void dispose() {
    c.removeListener(_onChange);
    _logScroll.dispose();
    super.dispose();
  }

  void _onChange() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_logScroll.hasClients) {
        _logScroll.jumpTo(_logScroll.position.maxScrollExtent);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          title: const Text('TabFlash – XIAO MG24'),
          actions: [
            IconButton(
              tooltip: 'Geräte neu suchen',
              onPressed: c.busy ? null : c.refresh,
              icon: const Icon(Icons.refresh),
            ),
          ],
          bottom: c.busy
              ? const PreferredSize(
                  preferredSize: Size.fromHeight(4),
                  child: LinearProgressIndicator(),
                )
              : null,
        ),
        body: LayoutBuilder(
          builder: (context, box) {
            final status = _StatusPanel(controller: c);
            final logPanel = _LogPanel(controller: c, scroll: _logScroll);
            if (box.maxWidth >= 900) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: 420, child: status),
                  const VerticalDivider(width: 1),
                  Expanded(child: logPanel),
                ],
              );
            }
            return Column(
              children: [
                Flexible(child: status),
                const Divider(height: 1),
                Expanded(child: logPanel),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _StatusPanel extends StatelessWidget {
  const _StatusPanel({required this.controller});
  final FlasherController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final theme = Theme.of(context);
    final device = c.device;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _StateBanner(state: c.state),
        const SizedBox(height: 12),
        if (c.devices.length > 1)
          DropdownButton<String>(
            isExpanded: true,
            value: device?.deviceName,
            items: [
              for (final d in c.devices)
                DropdownMenuItem(value: d.deviceName, child: Text(d.label)),
            ],
            onChanged: c.busy
                ? null
                : (name) => c.selectDevice(
                    c.devices.firstWhere((d) => d.deviceName == name),
                  ),
          )
        else if (device != null)
          Text(device.label, style: theme.textTheme.titleMedium),
        if (device != null && !device.isXiaoMg24)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Nicht die erwarteten IDs 2886:0062 des XIAO MG24.',
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              key: const Key('connectProbe'),
              onPressed: c.busy || device == null ? null : c.connectProbe,
              icon: const Icon(Icons.usb),
              label: const Text('Adapter verbinden (M1)'),
            ),
            FilledButton.icon(
              key: const Key('connectTarget'),
              onPressed: c.busy || device == null ? null : c.connectTarget,
              icon: const Icon(Icons.memory),
              label: const Text('SWD testen (M2)'),
            ),
            OutlinedButton(
              onPressed:
                  c.busy ||
                      c.state == ProbeState.found ||
                      c.state == ProbeState.noDevice
                  ? null
                  : c.disconnect,
              child: const Text('Trennen'),
            ),
          ],
        ),
        if (c.probeInfo != null) ...[
          const SizedBox(height: 20),
          Text('CMSIS-DAP-Adapter', style: theme.textTheme.titleSmall),
          _KeyValues(c.probeInfo!.toDisplayMap()),
        ],
        if (c.dpidr != null) ...[
          const SizedBox(height: 20),
          Text('Ziel (SWD)', style: theme.textTheme.titleSmall),
          _KeyValues({
            'DPIDR': '0x${c.dpidr!.raw.toRadixString(16).padLeft(8, '0')}',
            'DP-Version': 'DPv${c.dpidr!.version}',
            'Designer': c.dpidr!.isArm
                ? 'ARM'
                : '0x${c.dpidr!.designer.toRadixString(16)}',
            for (final ap in c.aps)
              'AP${ap.apsel}':
                  '${ap.typeName} (0x${ap.raw.toRadixString(16).padLeft(8, '0')})',
            if (c.cpuId != null)
              'CPUID': '0x${c.cpuId!.raw.toRadixString(16).padLeft(8, '0')}',
            if (c.cpuId != null)
              'Kern':
                  '${c.cpuId!.coreName} r${c.cpuId!.variant}p${c.cpuId!.revision}',
          }),
        ],
        const SizedBox(height: 20),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('DAP-Rohdaten loggen'),
          value: c.verboseDap,
          onChanged: c.setVerbose,
        ),
      ],
    );
  }
}

class _StateBanner extends StatelessWidget {
  const _StateBanner({required this.state});
  final ProbeState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (text, color, icon) = switch (state) {
      ProbeState.noDevice => (
        'Kein Board gefunden. XIAO MG24 per USB-C anstecken.',
        scheme.surfaceContainerHighest,
        Icons.usb_off,
      ),
      ProbeState.found => (
        'Board gefunden, nicht verbunden.',
        scheme.secondaryContainer,
        Icons.usb,
      ),
      ProbeState.probeConnected => (
        'CMSIS-DAP-Adapter verbunden.',
        scheme.tertiaryContainer,
        Icons.cable,
      ),
      ProbeState.targetConnected => (
        'MG24 per SWD erreichbar.',
        scheme.primaryContainer,
        Icons.check_circle,
      ),
    };
    return Card(
      color: color,
      child: ListTile(leading: Icon(icon), title: Text(text)),
    );
  }
}

class _KeyValues extends StatelessWidget {
  const _KeyValues(this.values);
  final Map<String, String> values;

  @override
  Widget build(BuildContext context) {
    return Table(
      columnWidths: const {0: IntrinsicColumnWidth()},
      children: [
        for (final e in values.entries)
          TableRow(
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 12, top: 2, bottom: 2),
                child: Text(e.key, style: const TextStyle(color: Colors.grey)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: SelectableText(
                  e.value,
                  style: const TextStyle(fontFamily: 'monospace'),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

class _LogPanel extends StatelessWidget {
  const _LogPanel({required this.controller, required this.scroll});
  final FlasherController controller;
  final ScrollController scroll;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
          child: Row(
            children: [
              Text('Log', style: theme.textTheme.titleSmall),
              const Spacer(),
              IconButton(
                tooltip: 'Log kopieren',
                icon: const Icon(Icons.copy),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: c.logText));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Log kopiert')),
                    );
                  }
                },
              ),
              IconButton(
                tooltip: 'Log leeren',
                icon: const Icon(Icons.delete_outline),
                onPressed: c.clearLog,
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            itemCount: c.log.length,
            itemBuilder: (context, i) {
              final l = c.log[i];
              return Text(
                l.toString(),
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  color: l.isError ? theme.colorScheme.error : null,
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
