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
              subtitle: Text(
                '${session.frameCount} fotografias'
                '${session.capturePlanId == null ? '' : ' · ${session.capturePlanId}'}',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SessionGalleryScreen(session: session),
                ),
              ),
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

class SessionGalleryScreen extends StatelessWidget {
  const SessionGalleryScreen({required this.session, super.key});

  final SphereStoredSession session;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text('${session.frameCount} fotografias'),
      actions: [
        if (session.panoramaPath != null)
          IconButton(
            tooltip: 'Ver panorâmica',
            icon: const Icon(Icons.panorama),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => SpherePanoramaViewer(
                  image: FileImage(File(session.panoramaPath!)),
                ),
              ),
            ),
          ),
      ],
    ),
    body: GridView.builder(
      padding: const EdgeInsets.all(8),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: session.framePaths.length,
      itemBuilder: (context, index) {
        final path = session.framePaths[index];
        return InkWell(
          onTap: () => showDialog<void>(
            context: context,
            builder: (_) =>
                Dialog(child: InteractiveViewer(child: Image.file(File(path)))),
          ),
          child: Image.file(File(path), fit: BoxFit.cover),
        );
      },
    ),
  );
}
