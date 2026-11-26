import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sphere_360/sphere_360.dart';

import 'features/gallery/bloc/session_gallery_cubit.dart';
import 'features/gallery/bloc/session_gallery_state.dart';
import 'features/gallery/presentation/session_gallery_screen.dart';
import 'features/capture/bloc/capture_launch_cubit.dart';
import 'features/capture/bloc/capture_launch_state.dart';

const _sphereAiBackendUrl = String.fromEnvironment(
  'SPHERE_AI_BACKEND_URL',
  defaultValue: 'http://192.168.1.12:8787/v1/panorama-enhancements',
);

void main() => runApp(const Sphere360Demo());

class Sphere360Demo extends StatelessWidget {
  const Sphere360Demo({super.key});

  @override
  Widget build(BuildContext context) =>
      RepositoryProvider<SphereGalleryRepository>(
        create: (_) => SphereGalleryRepositoryImpl(
          sessionStore: const SphereSessionStore(),
          panoramaService: SpherePanoramaService(),
        ),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.indigo),
          home: MultiBlocProvider(
            providers: [
              BlocProvider(
                create: (context) => SessionGalleryCubit(
                  repository: context.read<SphereGalleryRepository>(),
                )..load(),
              ),
              BlocProvider(
                create: (_) => CaptureLaunchCubit(
              cameraDiscovery: SphereCameraDiscoveryService(),
                ),
              ),
            ],
            child: const DemoHomeScreen(),
          ),
        ),
      );
}

class DemoHomeScreen extends StatefulWidget {
  const DemoHomeScreen({super.key});

  @override
  State<DemoHomeScreen> createState() => _DemoHomeScreenState();
}

class _DemoHomeScreenState extends State<DemoHomeScreen> {
  SessionGalleryCubit get _sessionsCubit => context.read<SessionGalleryCubit>();
  CaptureLaunchCubit get _captureCubit => context.read<CaptureLaunchCubit>();

  Future<void> _startCapture() async {
    try {
      final options = await _captureCubit.discoverCameras();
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
      if (session != null) await _sessionsCubit.load(refreshing: true);
    } catch (error) {
      if (mounted) {
        _showError('Não foi possível descobrir as câmeras: $error');
      }
    } finally {
      if (mounted) _captureCubit.finishLaunch();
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
    floatingActionButton: BlocBuilder<CaptureLaunchCubit, CaptureLaunchState>(
      builder: (context, state) => FloatingActionButton.extended(
        onPressed: state.isDiscovering ? null : _startCapture,
        icon: state.isDiscovering
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.camera_alt),
        label: const Text('Nova captura'),
      ),
    ),
  );

  Widget _buildBody() => BlocBuilder<SessionGalleryCubit, SessionGalleryState>(
    bloc: _sessionsCubit,
    builder: (context, state) {
      if (state.status == SessionGalleryStatus.loading) {
        return const Center(child: CircularProgressIndicator());
      }
      if (state.status == SessionGalleryStatus.error &&
          state.sessions.isEmpty) {
        return Center(
          child: Text(
            'Não foi possível carregar as capturas: ${state.message}',
          ),
        );
      }
      if (state.sessions.isEmpty) {
        return RefreshIndicator(
          onRefresh: () => _sessionsCubit.load(refreshing: true),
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
        onRefresh: () => _sessionsCubit.load(refreshing: true),
        child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
          itemCount: state.sessions.length,
          itemBuilder: (context, index) {
            final session = state.sessions[index];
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
                      builder: (_) => BlocProvider(
                        create: (context) => SessionGalleryCubit(
                          repository: context.read<SphereGalleryRepository>(),
                          initialSession: session,
                        )..load(),
                        child: SessionGalleryScreen(
                          session: session,
                          backendUri: Uri.parse(_sphereAiBackendUrl),
                        ),
                      ),
                    ),
                  );
                  if (changed == true) {
                    await _sessionsCubit.load(refreshing: true);
                  }
                },
              ),
            );
          },
        ),
      );
    },
  );

  String _formatDate(DateTime date) {
    final local = date.toLocal();
    final day = local.day.toString().padLeft(2, '0');
    final month = local.month.toString().padLeft(2, '0');
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    return '$day/$month/${local.year} $hour:$minute';
  }
}
