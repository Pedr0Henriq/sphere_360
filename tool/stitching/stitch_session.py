#!/usr/bin/env python3
"""CLI for the quaternion-guided stitching proof of concept."""

from __future__ import annotations

import argparse
from pathlib import Path

from equirectangular_stitcher import (
    compose_equirectangular,
    load_session,
    refine_frame_orientations,
    refine_orientations_from_visual_matches,
    diagnose_visual_matches,
    estimate_exposure_gains,
    write_outputs,
)
from sift_refinement import refine_with_sift, write_sift_report
from opencv_seam_compositor import compose_with_opencv_seams
from local_warp_compositor import compose_with_local_warps


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session_dir", type=Path)
    parser.add_argument("--output-dir", type=Path, default=None)
    parser.add_argument("--width", type=int, default=2048)
    parser.add_argument("--height", type=int, default=1024)
    parser.add_argument("--fov-horizontal", type=float, default=None)
    parser.add_argument("--fov-vertical", type=float, default=None)
    parser.add_argument(
        "--refine",
        action="store_true",
        help="faz uma busca local de pequenos ajustes de orientação nas sobreposições",
    )
    parser.add_argument(
        "--visual-refine",
        action="store_true",
        help="usa correspondências visuais para ajustar pequenas rotações",
    )
    parser.add_argument(
        "--diagnose-matches",
        action="store_true",
        help="gera relatório e imagens dos matches sem alterar o panorama",
    )
    parser.add_argument(
        "--sift-refine",
        action="store_true",
        help="usa SIFT, RANSAC e otimização global das orientações",
    )
    parser.add_argument("--refine-passes", type=int, default=1)
    parser.add_argument(
        "--blend-mode",
        choices=("blend", "max", "seam", "anti-ghost", "cv-seam", "cv-multiband", "local-warp"),
        default="blend",
        help="blend ponderado ou seleção do pixel mais central",
    )
    parser.add_argument(
        "--exposure-compensation",
        action="store_true",
        help="corrige ganhos de cor usando regiões sobrepostas",
    )
    args = parser.parse_args()

    if args.diagnose_matches and (args.refine or args.visual_refine or args.sift_refine):
        parser.error("--diagnose-matches não pode ser combinado com refinamento")

    session = load_session(
        args.session_dir,
        horizontal_fov=args.fov_horizontal,
        vertical_fov=args.fov_vertical,
    )
    output_dir = args.output_dir or Path("tool/output/stitching") / session.session_id
    if args.diagnose_matches:
        diagnose_dir = args.output_dir or output_dir / "match_diagnostics"
        report = diagnose_visual_matches(session, diagnose_dir)
        print(f"Diagnóstico escrito em: {diagnose_dir}")
        print(f"Pares analisados: {report['pairsAnalyzed']}")
        print(
            "Melhores inliers angulares: "
            f"{max((pair['angularInliers'] for pair in report['pairs']), default=0)}"
        )
        return 0
    refined_quaternions = None
    refinement_diagnostics = None
    compose_session = session
    sift_report = None
    homography_pairs = ()
    exposure_gains = None
    exposure_report = None
    refinement_method = None
    if args.refine and args.visual_refine:
        parser.error("use apenas uma entre --refine e --visual-refine")
    if args.sift_refine:
        print("Refinando orientações com SIFT/RANSAC...")
        try:
            sift_result = refine_with_sift(session)
        except RuntimeError as error:
            parser.error(str(error))
        refined_quaternions = sift_result.quaternions
        homography_pairs = sift_result.homography_pairs
        compose_session = session.__class__(
            session_id=session.session_id,
            frames=session.frames,
            horizontal_fov=sift_result.horizontal_fov,
            vertical_fov=sift_result.vertical_fov,
            warnings=session.warnings,
        )
        sift_report = sift_result.report
        refinement_diagnostics = [{"sift": sift_report}]
        refinement_method = "SIFT + RANSAC + least_squares"
        write_sift_report(sift_report, output_dir / "sift")
    elif args.visual_refine:
        print("Encontrando correspondências visuais nas áreas sobrepostas...")
        refined_quaternions, refinement_diagnostics = refine_orientations_from_visual_matches(
            session, passes=max(1, args.refine_passes)
        )
    elif args.refine:
        print("Refinando orientações nas áreas sobrepostas...")
        refined_quaternions, refinement_diagnostics = refine_frame_orientations(
            session, passes=max(1, args.refine_passes)
        )
    if args.exposure_compensation:
        print("Estimando compensação de exposição...")
        correspondence_pairs = getattr(sift_result, "photometric_pairs", ()) if args.sift_refine else ()
        exposure_gains, exposure_report = estimate_exposure_gains(
            compose_session, correspondence_pairs=correspondence_pairs
        )
    if args.blend_mode == "local-warp":
        output, coverage, valid_mask, report = compose_with_local_warps(
            compose_session,
            homography_pairs,
            output_size=(args.width, args.height),
            refined_quaternions=refined_quaternions,
            exposure_gains=exposure_gains,
        )
    elif args.blend_mode in {"cv-seam", "cv-multiband"}:
        output, coverage, valid_mask, report = compose_with_opencv_seams(
            compose_session,
            output_size=(args.width, args.height),
            refined_quaternions=refined_quaternions,
            exposure_gains=exposure_gains,
            multiband=args.blend_mode == "cv-multiband",
        )
    else:
        output, coverage, valid_mask, report = compose_equirectangular(
            compose_session,
            output_size=(args.width, args.height),
            refined_quaternions=refined_quaternions,
            refinement_diagnostics=refinement_diagnostics,
            blend_mode=args.blend_mode,
            exposure_gains=exposure_gains,
            exposure_report=exposure_report,
            refinement_method=refinement_method,
        )
    write_outputs(output, coverage, valid_mask, report, output_dir)
    print(f"Resultados escritos em: {output_dir}")
    print(f"Pixels projetados: {report['projectedPixelPercent']:.2f}%")
    if report["warnings"]:
        print("Avisos:")
        for warning in report["warnings"]:
            print(f"- {warning}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
