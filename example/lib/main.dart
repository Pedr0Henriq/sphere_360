import 'dart:io';

import 'package:flutter/material.dart';
import 'package:sphere_360/sphere_360.dart';

void main() => runApp(const Sphere360Demo());

class Sphere360Demo extends StatelessWidget {
  const Sphere360Demo({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.indigo),
    home: const DemoHomeScreen(),
  );
}

class DemoHomeScreen extends StatefulWidget {
  const DemoHomeScreen({super.key});

  @override
  State<DemoHomeScreen> createState() => _DemoHomeScreenState();
}

class _DemoHomeScreenState extends State<DemoHomeScreen> {
  final _store = const SphereSessionStore();
  final _discovery = SphereCameraDiscoveryService();
  List<SphereStoredSession> _sessions = const [];
  bool _loading = true;
  bool _starting = false;

  @override
  void initState() {
    super.initState();
    _loadSessions();
  }

  Future<void> _loadSessions() async {
    try {
      final sessions = await _store.listSessions();
      if (!mounted) return;
      setState(() {
        _sessions = sessions;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      _showError('Não foi possível carregar as capturas: $error');
    }
  }

  Future<void> _startCapture() async {
    if (_starting) return;
    setState(() => _starting = true);
    try {
      final options = await _discovery.discover();
      if (!mounted) return;
      if (options.isEmpty) {
        _showNoCamera();
        return;
      }

      final selected = options.length == 1
          ? options.single
          : await _chooseCamera(options);
      if (!mounted || selected == null) return;

      final session = await Navigator.of(context).push<SphereCaptureSession>(
        MaterialPageRoute(
          builder: (routeContext) => SphereCaptureScreen(
            cameraOption: selected,
            onCompleted: (result) => Navigator.of(routeContext).pop(result),
            onCancelled: () => Navigator.of(routeContext).pop(),
          ),
        ),
      );
      if (session != null) await _loadSessions();
    } catch (error) {
      if (mounted) {
        _showError('Não foi possível descobrir as câmeras: $error');
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<SphereCameraOption?> _chooseCamera(List<SphereCameraOption> options) {
    return showModalBottomSheet<SphereCameraOption>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text('Escolha a câmera'),
              subtitle: Text('Selecione a lente para esta captura.'),
            ),
            for (final option in options)
              ListTile(
                leading: const Icon(Icons.camera_alt_outlined),
                title: Text(option.label),
                onTap: () => Navigator.pop(context, option),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _showNoCamera() {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text(
          'Nenhuma câmera traseira utilizável foi encontrada.',
        ),
        action: SnackBarAction(
          label: 'Tentar novamente',
          onPressed: _startCapture,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Minhas capturas')),
    body: _buildBody(),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: _starting ? null : _startCapture,
      icon: _starting
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.camera_alt),
      label: const Text('Nova captura'),
    ),
  );

  Widget _buildBody() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_sessions.isEmpty) {
      return RefreshIndicator(
        onRefresh: _loadSessions,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            SizedBox(height: 220),
            Icon(Icons.photo_library_outlined, size: 56),
            SizedBox(height: 16),
            Center(child: Text('Nenhuma captura salva')),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _loadSessions,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
        itemCount: _sessions.length,
        itemBuilder: (context, index) {
          final session = _sessions[index];
          return Card(
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              contentPadding: const EdgeInsets.all(8),
              leading: SizedBox(
                width: 72,
                height: 72,
                child: Image.file(
                  File(session.panoramaPath ?? session.framePaths.first),
                  fit: BoxFit.cover,
                ),
              ),
              title: Text('Captura ${_formatDate(session.modifiedAt)}'),
              subtitle: Text('${session.frameCount} fotografias'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                final changed = await Navigator.of(context).push<bool>(
                  MaterialPageRoute<bool>(
                    builder: (_) => SessionGalleryScreen(session: session),
                  ),
                );
                if (changed == true) await _loadSessions();
              },
            ),
          );
        },
      ),
    );
  }

  String _formatDate(DateTime date) {
    final local = date.toLocal();
    final day = local.day.toString().padLeft(2, '0');
    final month = local.month.toString().padLeft(2, '0');
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    return '$day/$month/${local.year} $hour:$minute';
  }
}

class SessionGalleryScreen extends StatefulWidget {
  const SessionGalleryScreen({required this.session, super.key});

  final SphereStoredSession session;

  @override
  State<SessionGalleryScreen> createState() => _SessionGalleryScreenState();
}

class _SessionGalleryScreenState extends State<SessionGalleryScreen> {
  final _store = const SphereSessionStore();
  late SphereStoredSession _session = widget.session;
  bool _generating = false;
  bool _deleting = false;

  Future<void> _generatePanorama() async {
    if (_generating || _deleting) return;
    setState(() => _generating = true);
    try {
      final directory = await _store.sessionDirectoryPath(_session.id);
      await SpherePanoramaService().generate(sessionDirectory: directory);
      final refreshed = (await _store.listSessions()).where(
        (item) => item.id == _session.id,
      );
      if (!mounted) return;
      if (refreshed.isEmpty) {
        throw StateError('A sessão não foi encontrada após a geração.');
      }
      setState(() => _session = refreshed.first);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Panorama gerado com sucesso.')),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Não foi possível gerar o panorama: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  Future<void> _deleteSession() async {
    if (_generating || _deleting) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Apagar captura?'),
        content: const Text(
          'As fotografias e o panorama desta sessão serão removidos.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Apagar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _deleting = true);
    try {
      await _store.deleteSession(_session.id);
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() => _deleting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Não foi possível apagar a sessão: $error')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final panorama = _session.panoramaPath;
    return Scaffold(
      appBar: AppBar(
        title: Text('${_session.frameCount} fotografias'),
        actions: [
          if (panorama != null)
            IconButton(
              tooltip: 'Ver panorâmica',
              icon: const Icon(Icons.panorama),
              onPressed: _generating || _deleting
                  ? null
                  : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => SpherePanoramaViewer(
                          image: FileImage(File(panorama)),
                        ),
                      ),
                    ),
            ),
          IconButton(
            tooltip: 'Apagar sessão',
            icon: const Icon(Icons.delete_outline),
            onPressed: _generating || _deleting ? null : _deleteSession,
          ),
        ],
      ),
      body: Column(
        children: [
          if (_session.framePaths.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _generating || _deleting
                      ? null
                      : _generatePanorama,
                  icon: _generating
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.auto_awesome),
                  label: Text(
                    _generating
                        ? 'Gerando panorama…'
                        : panorama == null
                        ? 'Gerar panorama'
                        : 'Regenerar panorama',
                  ),
                ),
              ),
            ),
          Expanded(
            child: GridView.builder(
              padding: const EdgeInsets.all(8),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
              ),
              itemCount: _session.framePaths.length,
              itemBuilder: (context, index) {
                final path = _session.framePaths[index];
                return InkWell(
                  onTap: () => showDialog<void>(
                    context: context,
                    builder: (_) => Dialog(
                      child: InteractiveViewer(child: Image.file(File(path))),
                    ),
                  ),
                  child: Image.file(File(path), fit: BoxFit.cover),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
