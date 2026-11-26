import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sphere_360/sphere_360.dart';

import '../bloc/session_gallery_cubit.dart';
import '../bloc/session_gallery_state.dart';

class SessionGalleryScreen extends StatefulWidget {
  const SessionGalleryScreen({
    required this.session,
    required this.backendUri,
    super.key,
  });

  final SphereStoredSession session;
  final Uri backendUri;

  @override
  State<SessionGalleryScreen> createState() => _SessionGalleryScreenState();
}

class _SessionGalleryScreenState extends State<SessionGalleryScreen> {
  SessionGalleryCubit get _galleryCubit => context.read<SessionGalleryCubit>();

  Future<void> _enhancePanorama() async {
    final session = _galleryCubit.state.selectedSession ?? widget.session;
    final original = session.panoramaPath;
    if (original == null ||
        _galleryCubit.state.operation != GalleryOperation.none) {
      return;
    }
    final replacing = session.enhancedPanoramaPath != null;
    final consent = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Aprimorar panorama com IA?'),
        content: Text(
          replacing
              ? 'Uma nova chamada poderá substituir o aprimoramento salvo. '
                    'A imagem original permanecerá intacta e a imagem será enviada ao backend configurado.'
              : 'O panorama será enviado ao backend configurado e poderá ser processado por um serviço externo. '
                    'A IA pode alterar detalhes, embora o prompt peça preservação da estrutura.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(replacing ? 'Gerar novamente' : 'Enviar e aprimorar'),
          ),
        ],
      ),
    );
    if (consent != true || !mounted) return;
    await _galleryCubit.enhance(
      session.id,
      widget.backendUri,
      replaceExisting: replacing,
    );
    if (!mounted || _galleryCubit.state.message != null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Panorama aprimorado salvo para inspeção.')),
    );
  }

  Future<void> _generatePanorama() async {
    final session = _galleryCubit.state.selectedSession ?? widget.session;
    if (_galleryCubit.state.operation != GalleryOperation.none) return;
    await _galleryCubit.generate(session.id);
    if (!mounted || _galleryCubit.state.message != null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Panorama gerado com sucesso.')),
    );
  }

  Future<void> _discardEnhancement() async {
    final session = _galleryCubit.state.selectedSession ?? widget.session;
    if (session.enhancedPanoramaPath == null ||
        _galleryCubit.state.operation != GalleryOperation.none) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Descartar aprimoramento?'),
        content: const Text(
          'Somente a saída experimental da IA será removida. O panorama original permanecerá intacto.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Descartar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _galleryCubit.discard(session.id);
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
        final displayedPanorama = state.showEnhanced
            ? session.enhancedPanoramaPath ?? panorama
            : panorama;
        return Scaffold(
          appBar: AppBar(
            title: Text('${session.frameCount} fotografias'),
            actions: [
              if (displayedPanorama != null)
                IconButton(
                  tooltip: state.showEnhanced
                      ? 'Ver panorâmica aprimorada'
                      : 'Ver panorâmica original',
                  icon: const Icon(Icons.panorama),
                  onPressed: isBusy
                      ? null
                      : () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => SpherePanoramaViewer(
                              image: FileImage(File(displayedPanorama)),
                            ),
                          ),
                        ),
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
            child: Column(
              children: [
                if (session.framePaths.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: isBusy ? null : _generatePanorama,
                        icon: state.operation == GalleryOperation.generating
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.auto_awesome),
                        label: Text(
                          state.operation == GalleryOperation.generating
                              ? 'Gerando panorama…'
                              : panorama == null
                              ? 'Gerar panorama'
                              : 'Regenerar panorama',
                        ),
                      ),
                    ),
                  ),
                if (panorama != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (session.enhancedPanoramaPath != null)
                          SegmentedButton<bool>(
                            segments: const [
                              ButtonSegment(
                                value: false,
                                label: Text('Original'),
                              ),
                              ButtonSegment(
                                value: true,
                                label: Text('Aprimorado'),
                              ),
                            ],
                            selected: {state.showEnhanced},
                            onSelectionChanged: isBusy
                                ? null
                                : (selection) => _galleryCubit.setShowEnhanced(
                                    selection.first,
                                  ),
                          ),
                        const SizedBox(height: 8),
                        FilledButton.icon(
                          onPressed: isBusy ? null : _enhancePanorama,
                          icon: state.operation == GalleryOperation.enhancing
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.auto_awesome),
                          label: Text(
                            state.operation == GalleryOperation.enhancing
                                ? 'Aprimorando com IA…'
                                : session.enhancedPanoramaPath == null
                                ? 'Aprimorar com IA'
                                : 'Aprimorar novamente',
                          ),
                        ),
                        if (session.enhancedPanoramaPath != null) ...[
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: isBusy ? null : _discardEnhancement,
                            icon: const Icon(Icons.delete_outline),
                            label: const Text('Descartar aprimoramento'),
                          ),
                        ],
                      ],
                    ),
                  ),
                Expanded(
                  child: GridView.builder(
                    padding: const EdgeInsets.all(8),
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
                        child: Image.file(File(path), fit: BoxFit.cover),
                      );
                    },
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
