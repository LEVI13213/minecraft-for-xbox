//! `move_off_page`, moved out of `gfx.rs` unchanged.
use super::*;

/// `Renderer::compact_arena`'s and `shrink_translucent`'s moves: what the meshes
/// hold on `page` of `arena` (`part`) goes to its other pages in video memory,
/// until the next range would pass `budget` bytes (it keeps what is left; the
/// first range moves whatever its size, so none keeps the page closed), the
/// copies into `encoder`, the ranges' flat draw ids (`flat`) and, in the
/// section arena, GPU culling's records (`records`) along.
///
/// Returns `(moved, released)`: whether any mesh was moved, and the arena ranges
/// `(page, start, vertices)` that were vacated by the move. The caller decides
/// when to release them (immediately or deferred) so the GPU's copy commands
/// complete before the range is reused for different mesh data.
pub(super) fn move_off_page<'a>(
    arena: &mut arena::Arena,
    encoder: &mut wgpu::CommandEncoder,
    mut flat: Option<(&mut flat::Flat, &wgpu::Device, &mut upload::Uploads)>,
    mut records: Option<&mut gpu_culling::Records>,
    meshes: impl Iterator<Item = &'a mut SectionGpu>,
    page: u32,
    part: Part,
    budget: &mut u64,
) -> (bool, Vec<(u32, u64, u64)>) {
    debug_assert!(
        records.is_none() || matches!(part, Part::Section { .. }),
        "records follow the section arena's ranges"
    );
    let mut moved = false;
    let mut released = Vec::new();
    for s in meshes {
        // Nothing of a mesh here: split, one without solid quads (its (0, 0) is no
        // range of page 0); in the other arenas, one without translucent quads.
        let Some((_, start, vertices)) = part.of(s).filter(|r| r.0 == page) else {
            continue;
        };
        let bytes = vertices * arena.stride();
        if moved && bytes > *budget {
            break;
        }
        let Some(to) = arena.alloc_moved(vertices) else {
            return (false, released);
        };
        arena.copy(encoder, (page, start), to, vertices);
        // Defer the release: the copy command hasn't executed on the GPU yet.
        // Releasing immediately would let the range be reallocated before the copy
        // completes, causing the GPU to read stale or mixed data (vanishing chunks).
        released.push((page, start, vertices));
        if let (Some((flat, device, uploads)), Some(id)) = (&mut flat, s.flat_id) {
            let key = match part {
                Part::Translucent => to.0 + flat::TRANSLUCENT_KEYS,
                _ => to.0,
            };
            flat.place(device, encoder, uploads, id, key, to.1, vertices);
        }
        part.set(s, to);
        // Its solid quads start the range in either layout.
        if let (Part::Section { .. }, Some(records), Some(id)) =
            (part, records.as_deref_mut(), s.gpu_id)
        {
            records.relocate(id, to.0, u64::from(s.solid_base()));
        }
        *budget = budget.saturating_sub(bytes);
        moved = true;
    }
    (true, released)
}
