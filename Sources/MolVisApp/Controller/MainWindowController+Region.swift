import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Scalar-field region integration.
extension MainWindowController {
    /// Compute the region integral for the current sidebar region inputs and
    /// write the summary (or an error) back into the sidebar state. Guards
    /// against recomputing when the inputs are unchanged from the last call.
    func recomputeRegionIntegration() {
        let stateRef = state
        // Guard: skip when no field is present.
        guard let field = scene.scalarField else {
            state.regionResultSummary = ""
            state.regionComputeError = nil
            return
        }
        let shape = state.regionShape
        let center = state.regionCenter
        let halfExtents = state.regionHalfExtents
        let radius = state.regionRadius
        // Guard: only recompute when the region inputs actually changed. The
        // first call always computes so the sidebar shows an initial readout.
        if hasComputedRegion && shape == lastRegionShape && center == lastRegionCenter
            && halfExtents == lastRegionHalfExtents && radius == lastRegionRadius {
            return
        }
        hasComputedRegion = true
        lastRegionShape = shape
        lastRegionCenter = center
        lastRegionHalfExtents = halfExtents
        lastRegionRadius = radius
        let region = IntegrationRegion(shape: shape, center: center,
                                        halfExtents: halfExtents, radius: radius)
        if let result = RegionIntegration.integrate(field: field, region: region) {
            state.regionResultSummary = result.summary
            state.regionComputeError = nil
        } else {
            state.regionResultSummary = ""
            state.regionComputeError = "No samples in region"
        }
    }

    /// Compute the whole-field integral (RegionIntegration.integrateAll) and
    /// write the summary into the sidebar state. No-op when no field is present.
    func computeWholeFieldIntegration() {
        guard let field = scene.scalarField else {
            state.regionWholeFieldSummary = ""
            return
        }
        if let result = RegionIntegration.integrateAll(field: field) {
            state.regionWholeFieldSummary = "Whole field: " + result.summary
        } else {
            state.regionWholeFieldSummary = "Whole field: no samples"
        }
    }
}
