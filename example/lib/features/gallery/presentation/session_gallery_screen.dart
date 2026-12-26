import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sphere_360/sphere_360.dart';

import '../bloc/session_gallery_cubit.dart';
import '../bloc/session_gallery_state.dart';

class SessionGalleryScreen extends StatefulWidget {
  const SessionGalleryScreen({
    required this.session,
    super.key,
  });

  final SphereStoredSession session;

  @override
  State<SessionGalleryScreen> createState() => _SessionGalleryScreenState();
}

class _SessionGalleryScreenState extends State<SessionGalleryScreen> {
  SessionGalleryCubit get _galleryCubit => context.read<SessionGalleryCubit>();

  Future<void> _generatePanorama() async {
    final session = _galleryCubit.state.selectedSession ?? widget.session;
    if (_galleryCubit.state.operation != GalleryOperation.none) return;
    await _galleryCubit.generate(session.id);
    if (!mounted || _galleryCubit.state.message != null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Panorama gerado com sucesso.')),
    );
  }

  Future<void> _sharePanorama(String path) async {
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(path, mimeType: 'image/jpeg')],
          subject: 'Panorama 360°',
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Não foi possível compartilhar: $error')),
      );
    }
  }

  Future<void> _deleteSession() async {
    final session = _galleryCubit.state.selectedSession ?? widget.session;
    if (_galleryCubit.state.operation != GalleryOperation.none) return;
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

    await _galleryCubit.delete(session.id);
    if (mounted && _galleryCubit.state.message == null) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SessionGalleryCubit, SessionGalleryState>(
      bloc: _galleryCubit,
      builder: (context, state) {
        final session = state.selectedSession ?? widget.session;
        final isBusy = state.operation != GalleryOperation.none;
        final panorama = session.panoramaPath;
        return Scaffold(
          appBar: AppBar(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Detalhes da captura',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  '${session.frameCount} fotos',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
            actions: [
              if (panorama != null)
                IconButton(
                  tooltip: 'Ver panorâmica 360°',
                  icon: const Icon(Icons.panorama),
                  onPressed: isBusy
                      ? null
                      : () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => SpherePanoramaViewer(
                              key: ValueKey('$panorama#${state.imageRevision}'),
                              image: FileImage(File(panorama)),
                              maxElevationDegrees: session.isHorizontalPanorama
                                  ? 18
                                  : 82,
                              initialZoom: session.isHorizontalPanorama
                                  ? 1.8
                                  : 1,
                            ),
                          ),
                        ),
                ),
              if (panorama != null)
                IconButton(
                  tooltip: 'Compartilhar panorama',
                  icon: const Icon(Icons.share_outlined),
                  onPressed: isBusy ? null : () => _sharePanorama(panorama),
                ),
              IconButton(
                tooltip: 'Apagar sessão',
                icon: const Icon(Icons.delete_outline),
                onPressed: isBusy ? null : _deleteSession,
              ),
            ],
          ),
          body: BlocListener<SessionGalleryCubit, SessionGalleryState>(
            bloc: _galleryCubit,
            listener: (context, state) {
              if (state.message != null) {
                ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text(state.message!)));
              }
            },
            child: Stack(
              children: [
                Column(
                  children: [
                    if (panorama != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                        child: Card(
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: isBusy
                                ? null
                                : () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => SpherePanoramaViewer(
                                        key: ValueKey(
                                          '$panorama#${state.imageRevision}',
                                        ),
                                        image: FileImage(File(panorama)),
                                        maxElevationDegrees:
                                            session.isHorizontalPanorama
                                            ? 18
                                            : 82,
                                        initialZoom:
                                            session.isHorizontalPanorama
                                            ? 1.8
                                            : 1,
                                      ),
                                    ),
                                  ),
                            child: AspectRatio(
                              aspectRatio: 1.9,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  Image.file(
                                    File(panorama),
                                    key: ValueKey(
                                      '$panorama#${state.imageRevision}',
                                    ),
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) =>
                                        const ColoredBox(
                                          color: Color(0xFFE5F1F1),
                                          child: Center(
                                            child: Icon(
                                              Icons.broken_image_outlined,
                                              size: 40,
                                              color: Color(0xFF087E8B),
                                            ),
                                          ),
                                        ),
                                  ),
                                  Positioned(
                                    left: 12,
                                    top: 12,
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: Colors.white.withValues(
                                          alpha: .94,
                                        ),
                                        borderRadius: BorderRadius.circular(24),
                                      ),
                                      child: const Padding(
                                        padding: EdgeInsets.symmetric(
                                          horizontal: 11,
                                          vertical: 7,
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.panorama_rounded,
                                              size: 16,
                                              color: Color(0xFF087E8B),
                                            ),
                                            SizedBox(width: 6),
                                            Text(
                                              'Panorama 360°',
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  const Positioned(
                                    right: 12,
                                    bottom: 12,
                                    child: CircleAvatar(
                                      backgroundColor: Colors.white,
                                      child: Icon(
                                        Icons.threesixty_rounded,
                                        color: Color(0xFF142B3B),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (session.framePaths.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                        child: Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Row(
                              children: [
                                const CircleAvatar(
                                  backgroundColor: Color(0xFFE5F1F1),
                                  child: Icon(
                                    Icons.auto_awesome,
                                    color: Color(0xFF087E8B),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        panorama == null
                                            ? 'Pronta para montar'
                                            : 'Refazer panorama',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        '${session.frameCount} imagens capturadas',
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton.filledTonal(
                                  tooltip: panorama == null
                                      ? 'Gerar panorama'
                                      : 'Regenerar panorama',
                                  onPressed: isBusy ? null : _generatePanorama,
                                  icon:
                                      state.operation ==
                                          GalleryOperation.generating
                                      ? const SizedBox.square(
                                          dimension: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(Icons.arrow_forward_rounded),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
                      child: Row(
                        children: [
                          const Icon(Icons.photo_library_outlined, size: 18),
                          const SizedBox(width: 8),
                          Text(
                            'Fotos da captura',
                            style: Theme.of(context).textTheme.titleSmall
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          const Spacer(),
                          Text(
                            '${session.framePaths.length}',
                            style: Theme.of(context).textTheme.labelMedium
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: GridView.builder(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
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
                              builder: (_) => Dialog(
                                child: InteractiveViewer(
                                  child: Image.file(File(path)),
                                ),
                              ),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(18),
                              child: Image.file(
                                File(path),
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => const ColoredBox(
                                  color: Color(0xFFE5F1F1),
                                  child: Icon(
                                    Icons.broken_image_outlined,
                                    color: Color(0xFF087E8B),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
                if (state.operation == GalleryOperation.generating)
                  Positioned.fill(
                    child: ColoredBox(
                      color: Colors.black.withValues(alpha: 0.45),
                      child: Center(
                        child: Container(
                          margin: const EdgeInsets.symmetric(horizontal: 32),
                          padding: const EdgeInsets.fromLTRB(24, 24, 24, 22),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.surface,
                            borderRadius: BorderRadius.circular(24),
                            boxShadow: const [
                              BoxShadow(
                                color: Colors.black26,
                                blurRadius: 24,
                                offset: Offset(0, 10),
                              ),
                            ],
                          ),
                          child: const Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 38,
                                height: 38,
                                child: CircularProgressIndicator(
                                  strokeWidth: 3.2,
                                ),
                              ),
                              SizedBox(height: 16),
                              Text(
                                'Gerando panorama 360°…',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              SizedBox(height: 6),
                              Text(
                                'Alinhando e costurando as imagens localmente.',
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
