import Foundation
import simd

/// Everything the integral over a region depends on.
struct RegionInputs: Equatable {
    var field: FieldSamples
    var region: IntegrationRegion
}

/// Integration of the scalar field over a region or over all of it.
extension MainWindowController {
    /// Integrates the field over the region chosen in the sidebar. Large fields take a while, so the
    /// sum runs in the background and the newest region wins.
    func recomputeRegionIntegration() {
        guard let field = scene.scalarField else {
            forgetRegionIntegrals()
            return
        }
        let region = IntegrationRegion(shape: state.regionShape, center: state.regionCenter,
                                       halfExtents: state.regionHalfExtents, radius: state.regionRadius)
        let inputs = RegionInputs(field: FieldSamples(field: field), region: region)
        guard inputs != live.regionInputs else { return }
        live.regionInputs = inputs
        live.region.start(work: { isCancelled in
            RegionIntegration.integrate(field: field, region: region, isCancelled: isCancelled)
        }, deliver: { [weak self] result in
            guard let self else { return }
            self.state.show(result?.summary ?? "", in: \.regionResultSummary)
            self.state.show(result == nil ? "The region holds no part of the field" : nil, in: \.regionComputeError)
        })
    }

    /// Integrates the whole field, on request.
    func computeWholeFieldIntegration() {
        guard let field = scene.scalarField else {
            forgetRegionIntegrals()
            return
        }
        let result = RegionIntegration.integrateAll(field: field)
        state.regionWholeFieldSummary = "Whole field: " + (result?.summary ?? "no samples")
        live.wholeField = FieldSamples(field: field)
    }

    /// Call after the scene changed. The integrals on screen must belong to the field on screen, so
    /// the one over the region is worked out again and the one over the whole field is removed.
    func refreshRegionIntegrals() {
        let field = scene.scalarField.map(FieldSamples.init)
        if live.wholeField != field {
            live.wholeField = nil
            state.show("", in: \.regionWholeFieldSummary)
        }
        if live.regionInputs != nil, live.regionInputs?.field != field { recomputeRegionIntegration() }
    }

    private func forgetRegionIntegrals() {
        live.region.cancel()
        live.regionInputs = nil
        live.wholeField = nil
        state.show("", in: \.regionResultSummary)
        state.show(nil, in: \.regionComputeError)
        state.show("", in: \.regionWholeFieldSummary)
    }
}
