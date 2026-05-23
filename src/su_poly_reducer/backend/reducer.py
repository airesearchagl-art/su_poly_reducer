"""
Phase 6 — Multi-material QEM with UV seam protection.

Load strategy
─────────────
  OBJ with usemtl groups  →  trimesh.Scene  (one Trimesh per material)
  OBJ without usemtl      →  trimesh.Trimesh

Simplify strategy
─────────────────
  Scene:
    Each geometry is simplified independently.
    QEM never crosses material boundaries → inter-material UV seams are
    preserved exactly.

  Trimesh:
    fast_simplification.simplify(agg=3) is called for the geometry.
    UV coordinates are re-mapped via cKDTree nearest-original-vertex transfer:
    each output vertex receives the UV of its closest input vertex.
    This avoids the severe stretching caused by naive QEM vertex merging across
    UV seams, while remaining compatible with fast-simplification v0.1.x which
    does not expose a UV-aware cost function.

Export
──────
  trimesh.Scene.export(dst)  auto-generates .mtl alongside .obj when materials
  are present.
"""
import sys
from pathlib import Path

import numpy as np
import trimesh
import trimesh.visual
import fast_simplification
from scipy.spatial import cKDTree


# ---------------------------------------------------------------------------
# UV helpers
# ---------------------------------------------------------------------------

def _extract_uv(mesh: trimesh.Trimesh) -> "np.ndarray | None":
    """Return the UV array if vertex-aligned, else None."""
    try:
        uv = mesh.visual.uv
        if uv is not None and len(uv) == len(mesh.vertices):
            return np.asarray(uv, dtype=np.float32)
    except AttributeError:
        pass
    return None


def _transfer_uv(
    out_pts: np.ndarray,
    orig_pts: np.ndarray,
    orig_uv: np.ndarray,
) -> np.ndarray:
    """Map each simplified vertex to the UV of its nearest original vertex.

    Because fast_simplification may move collapsed vertices to an optimal QEM
    position (not necessarily an original position), we use a KD-tree query
    rather than the collapse index array.  The resulting UV is at worst a
    nearest-neighbour interpolation, which avoids dramatic texture stretching.
    """
    _, idx = cKDTree(orig_pts).query(out_pts)
    return orig_uv[idx].astype(np.float32)


# ---------------------------------------------------------------------------
# Core simplification
# ---------------------------------------------------------------------------

def _simplify_trimesh(mesh: trimesh.Trimesh, target_reduction: float) -> trimesh.Trimesh:
    """Simplify one Trimesh while preserving UV via nearest-vertex transfer.

    When called from _reduce_scene each mesh is a single-material group, so
    this function is never asked to simplify across a material boundary.
    """
    pts = np.asarray(mesh.vertices, dtype=np.float64)
    tri = np.asarray(mesh.faces,    dtype=np.int32)

    orig_uv = _extract_uv(mesh)
    mat     = getattr(mesh.visual, 'material', None)

    # agg=3: moderate aggression — reaches target reduction while preserving
    # mesh quality and keeping intra-seam vertex movement small.
    out_pts, out_faces = fast_simplification.simplify(
        pts, tri, target_reduction,
        agg=3,
    )

    result = trimesh.Trimesh(vertices=out_pts, faces=out_faces, process=False)

    if orig_uv is not None:
        new_uv = _transfer_uv(out_pts, pts, orig_uv)
        result.visual = trimesh.visual.TextureVisuals(uv=new_uv, material=mat)

    return result


def _reduce_scene(scene: trimesh.Scene, target_reduction: float) -> trimesh.Scene:
    """Simplify each geometry in a multi-material Scene independently.

    Processing per-material submeshes guarantees QEM never merges vertices
    across material boundaries, preserving those UV seams exactly.
    """
    new_geoms: dict[str, trimesh.Trimesh] = {}
    for name, mesh in scene.geometry.items():
        if len(mesh.faces) == 0:
            new_geoms[name] = mesh
            continue
        simplified = _simplify_trimesh(mesh, target_reduction)
        if len(simplified.faces) == 0:
            print(f"[reducer] WARNING: '{name}' → 0 faces; keeping original",
                  file=sys.stderr)
            new_geoms[name] = mesh
        else:
            new_geoms[name] = simplified
    return trimesh.Scene(geometry=new_geoms)


def reduce_loaded(loaded, target_reduction: float):
    """Dispatch to _reduce_scene or _simplify_trimesh."""
    if isinstance(loaded, trimesh.Scene):
        return _reduce_scene(loaded, target_reduction)
    result = _simplify_trimesh(loaded, target_reduction)
    if len(result.faces) == 0:
        raise RuntimeError("Simplification produced 0 faces; try a higher ratio.")
    return result


# ---------------------------------------------------------------------------
# Stats helpers
# ---------------------------------------------------------------------------

def _face_count(obj) -> int:
    if isinstance(obj, trimesh.Scene):
        return sum(len(m.faces) for m in obj.geometry.values())
    return len(obj.faces)


def _mat_count(obj) -> int:
    return len(obj.geometry) if isinstance(obj, trimesh.Scene) else 1


# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------

def main() -> None:
    if len(sys.argv) < 4:
        print("usage: reducer.py <input.obj> <output.obj> <ratio>", file=sys.stderr)
        sys.exit(1)

    src, dst, ratio_str = sys.argv[1], sys.argv[2], sys.argv[3]

    try:
        ratio = float(ratio_str)
    except ValueError:
        print(f"[reducer] ERROR: ratio must be a float, got '{ratio_str}'", file=sys.stderr)
        sys.exit(1)

    if not (0.0 < ratio <= 1.0):
        print(f"[reducer] ERROR: ratio must be in (0.0, 1.0]", file=sys.stderr)
        sys.exit(1)

    target_reduction = 1.0 - ratio  # fraction of faces to remove

    # Load without force="mesh" so multi-material Scene is preserved
    try:
        loaded = trimesh.load(src, process=False)
    except Exception as exc:
        print(f"[reducer] ERROR loading: {exc}", file=sys.stderr)
        sys.exit(1)

    n_before = _face_count(loaded)
    print(f"[reducer] loaded  : {_mat_count(loaded)} material(s), {n_before} faces")

    if ratio >= 1.0:
        simplified = loaded
    else:
        try:
            simplified = reduce_loaded(loaded, target_reduction)
        except Exception as exc:
            print(f"[reducer] ERROR during simplification: {exc}", file=sys.stderr)
            sys.exit(1)

    n_after = _face_count(simplified)
    actual  = n_after / n_before if n_before else 0.0
    print(
        f"[reducer] result  : {_mat_count(simplified)} material(s), "
        f"{n_after} faces ({actual * 100:.1f}%)"
    )

    # Export — trimesh auto-generates .mtl alongside .obj when materials exist
    try:
        simplified.export(dst)
        mtl_path = Path(dst).with_suffix('.mtl')
        if mtl_path.exists():
            print(f"[reducer] mtl     : {mtl_path}")
        print(f"[reducer] saved   : {dst}")
    except Exception as exc:
        print(f"[reducer] ERROR exporting: {exc}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
