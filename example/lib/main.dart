import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sphere_360/sphere_360.dart';
import 'package:talker_bloc_logger/talker_bloc_logger.dart';

import 'features/gallery/bloc/session_gallery_cubit.dart';
import 'features/gallery/bloc/session_gallery_state.dart';
import 'features/gallery/presentation/session_gallery_screen.dart';
import 'features/capture/bloc/capture_launch_cubit.dart';
import 'features/capture/bloc/capture_launch_state.dart';

const _sphereAiBackendUrl = String.fromEnvironment(
  'SPHERE_AI_BACKEND_URL',
  defaultValue: 'http://192.168.88.112:8787/v1/panorama-enhancements',
);

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  final talker = SphereLogger.talker;
  Bloc.observer = TalkerBlocObserver(
    talker: talker,
    settings: const TalkerBlocLoggerSettings(
      printEventFullData: false,
      printStateFullData: false,
    ),
  );

  FlutterError.onError = (details) {
    talker.handle(details.exception, details.stack, 'FlutterError');
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    talker.handle(error, stack, 'Uncaught PlatformError');
    return true;
  };

  runApp(const Sphere360Demo());
}

class Sphere360Demo extends StatelessWidget {
  const Sphere360Demo({super.key});

  static const _ink = Color(0xFF142B3B);
  static const _accent = Color(0xFF087E8B);

  @override
  Widget build(BuildContext context) =>
      RepositoryProvider<SphereGalleryRepository>(
        create: (_) => SphereGalleryRepositoryImpl(
          sessionStore: const SphereSessionStore(),
          panoramaService: SpherePanoramaService(),
        ),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          navigatorObservers: [TalkerRouteObserver(SphereLogger.talker)],
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: _accent,
              primary: _accent,
              surface: const Color(0xFFF6F8F9),
              onSurface: _ink,
            ),
            scaffoldBackgroundColor: const Color(0xFFF6F8F9),
            appBarTheme: const AppBarTheme(
              backgroundColor: Color(0xFFF6F8F9),
              foregroundColor: _ink,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              centerTitle: false,
            ),
            cardTheme: CardThemeData(
              color: Colors.white,
              elevation: 1,
              shadowColor: _ink.withValues(alpha: .08),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(24),
              ),
              margin: EdgeInsets.zero,
            ),
            filledButtonTheme: FilledButtonThemeData(
              style: FilledButton.styleFrom(
                minimumSize: const Size(48, 52),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                textStyle: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            outlinedButtonTheme: OutlinedButtonThemeData(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(48, 48),
                foregroundColor: _accent,
                side: BorderSide(color: _accent.withValues(alpha: .24)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
          ),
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
                  cameraPermission: const SphereCameraPermissionService(),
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _requestHomeCameraPermission();
    });
  }

  Future<void> _requestHomeCameraPermission() async {
    try {
      final granted = await _captureCubit.requestCameraPermission();
      if (mounted && !granted) {
        _showError('Permita o acesso à câmera para iniciar uma captura.');
      }
    } catch (error) {
      if (mounted) _showError('Não foi possível solicitar a câmera: $error');
    }
  }

  Future<void> _startCapture() async {
    try {
      final permissionGranted = await _captureCubit.requestCameraPermission();
      if (!mounted) return;
      if (!permissionGranted) {
        _showError('Permita o acesso à câmera para iniciar uma captura.');
        return;
      }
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
    appBar: AppBar(
      title: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Sphere360', style: TextStyle(fontWeight: FontWeight.w700)),
          Text(
            'Sua galeria panorâmica',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.normal),
          ),
        ],
      ),
      actions: [
        IconButton(
          tooltip: 'Logs (Talker)',
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => TalkerScreen(talker: SphereLogger.talker),
            ),
          ),
          icon: const Icon(Icons.terminal_rounded),
        ),
        IconButton(
          tooltip: 'Atualizar capturas',
          onPressed: () => _sessionsCubit.load(refreshing: true),
          icon: const Icon(Icons.refresh_rounded),
        ),
        const SizedBox(width: 8),
      ],
    ),
    body: _buildBody(),
    floatingActionButton: BlocBuilder<CaptureLaunchCubit, CaptureLaunchState>(
      builder: (context, state) => FloatingActionButton.extended(
        onPressed: state.isBusy ? null : _startCapture,
        icon: state.isBusy
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.camera_alt),
        label: const Text('Nova panorâmica'),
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
            padding: const EdgeInsets.fromLTRB(24, 40, 24, 120),
            children: [
              const SizedBox(height: 24),
              Container(
                height: 240,
                decoration: BoxDecoration(
                  color: const Color(0xFFE5F1F1),
                  borderRadius: BorderRadius.circular(32),
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned(
                      left: 32,
                      top: 36,
                      child: Icon(
                        Icons.circle_outlined,
                        size: 150,
                        color: const Color(0xFF087E8B).withValues(alpha: .08),
                      ),
                    ),
                    const Icon(
                      Icons.panorama_outlined,
                      size: 92,
                      color: Color(0xFF087E8B),
                    ),
                    Positioned(
                      bottom: 24,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: const Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          child: Text(
                            '360° × 180°',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 28),
              Text(
                'Seu espaço,\nem todas as direções.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w700, height: 1.15),
              ),
              const SizedBox(height: 12),
              Text(
                'Faça sua primeira captura guiada e transforme o ambiente em uma panorâmica imersiva.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
            ],
          ),
        );
      }

      return RefreshIndicator(
        onRefresh: () => _sessionsCubit.load(refreshing: true),
        child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 112),
          physics: const AlwaysScrollableScrollPhysics(),
          itemCount: state.sessions.length,
          itemBuilder: (context, index) {
            final session = state.sessions[index];
            return Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Card(
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () async {
                    await Navigator.of(context).push<bool>(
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
                    if (mounted) {
                      await _sessionsCubit.load(refreshing: true);
                    }
                  },
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AspectRatio(
                        aspectRatio: 1.9,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (session.panoramaPath != null)
                              Image.file(
                                File(session.panoramaPath!),
                                key: ValueKey(
                                  '${session.panoramaPath!}#${state.imageRevision}',
                                ),
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) =>
                                    _sessionPlaceholder(),
                              )
                            else if (session.framePaths.isNotEmpty)
                              Image.file(
                                File(session.framePaths.first),
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) =>
                                    _sessionPlaceholder(),
                              )
                            else
                              _sessionPlaceholder(),
                            Positioned(
                              left: 12,
                              top: 12,
                              child: _StatusPill(
                                icon: session.panoramaPath == null
                                    ? Icons.hourglass_top_rounded
                                    : Icons.panorama_rounded,
                                label: session.panoramaPath == null
                                    ? 'Em preparação'
                                    : 'Panorama pronto',
                              ),
                            ),
                            const Positioned(
                              right: 12,
                              bottom: 12,
                              child: CircleAvatar(
                                backgroundColor: Colors.white,
                                child: Icon(
                                  Icons.arrow_outward_rounded,
                                  color: Color(0xFF142B3B),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _formatDate(session.modifiedAt),
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w700),
                                  ),
                                  const SizedBox(height: 5),
                                  Text(
                                    '${session.frameCount} fotos  ·  Captura 360°',
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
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

  Widget _sessionPlaceholder() => const ColoredBox(
    color: Color(0xFFE5F1F1),
    child: Center(
      child: Icon(Icons.panorama_outlined, size: 48, color: Color(0xFF087E8B)),
    ),
  );
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: .94),
      borderRadius: BorderRadius.circular(24),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: const Color(0xFF087E8B)),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    ),
  );
}
