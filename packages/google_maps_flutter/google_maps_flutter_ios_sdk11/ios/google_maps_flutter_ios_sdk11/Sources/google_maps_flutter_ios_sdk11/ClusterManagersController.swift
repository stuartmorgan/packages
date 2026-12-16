// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import Flutter
import GoogleMaps
import GoogleMapsUtils

/// A controller that manages all of the cluster managers on a map.
class ClusterManagersController {
  private var clusterManagerIdentifierToManagers: [String: GMUClusterManager] = [:]
  private weak var eventDelegate: MapEventDelegate?
  private weak var mapView: GMSMapView?

  init(mapView: GMSMapView, eventDelegate: MapEventDelegate) {
    self.mapView = mapView
    self.eventDelegate = eventDelegate
  }

  deinit {
    // GMUClusterManager's destructor removes its markers from the map, which the Google Maps
    // SDK only allows on the main thread. This object can be released on any thread, so hand the
    // only remaining references to a box that is emptied on the main thread. No local variable may
    // keep a manager alive here, or it could end up being the last owner on this thread.
    if clusterManagerIdentifierToManagers.isEmpty || Thread.isMainThread { return }
    let box = MainThreadReleaseBox(Array(clusterManagerIdentifierToManagers.values))
    clusterManagerIdentifierToManagers.removeAll()
    Task { @MainActor in box.release() }
  }

  func add(_ clusterManagersToAdd: [PlatformClusterManager]) {
    for clusterManager in clusterManagersToAdd {
      addClusterManager(clusterManager.identifier)
    }
  }

  func addClusterManager(_ identifier: String) {
    guard let mapView = mapView else { return }
    let algorithm = GMUNonHierarchicalDistanceBasedAlgorithm()
    let iconGenerator = GMUDefaultClusterIconGenerator()
    let renderer = GMUDefaultClusterRenderer(mapView: mapView, clusterIconGenerator: iconGenerator)
    clusterManagerIdentifierToManagers[identifier] = GMUClusterManager(
      map: mapView,
      algorithm: algorithm,
      renderer: renderer
    )
  }

  func removeClusterManagers(withIdentifiers identifiers: [String]) {
    for identifier in identifiers {
      if let clusterManager = clusterManagerIdentifierToManagers[identifier] {
        clusterManager.clearItems()
        clusterManagerIdentifierToManagers.removeValue(forKey: identifier)
      }
    }
  }

  func clusterManager(withIdentifier identifier: String) -> GMUClusterManager? {
    return clusterManagerIdentifierToManagers[identifier]
  }

  func invokeClusteringForEachClusterManager() {
    clusterManagerIdentifierToManagers.values.forEach({ $0.cluster() })
  }

  func clusters(withIdentifier identifier: String) throws -> [PlatformCluster] {
    guard let clusterManager = clusterManagerIdentifierToManagers[identifier] else {
      throw PigeonError(
        code: "Invalid clusterManagerId",
        message: "getClusters called with invalid clusterManagerId",
        details: "clusterManagerId was: '\(identifier)'"
      )
    }
    guard let mapView = mapView else { return [] }

    // Ref:
    // https://github.com/googlemaps/google-maps-ios-utils/blob/0e7ed81f1bbd9d29e4529c40ae39b0791b0a0eb8/src/Clustering/GMUClusterManager.m#L94.
    let integralZoom = floorf(Float(mapView.camera.zoom) + 0.5)
    let clusters = clusterManager.algorithm.clusters(atZoom: integralZoom)
    return clusters.map { PlatformCluster.make(from: $0, clusterManagerIdentifier: identifier) }
  }

  func didTap(_ cluster: GMUStaticCluster) {
    guard let clusterManagerId = clusterManagerIdentifier(for: cluster) else { return }
    let platformCluster = PlatformCluster.make(
      from: cluster, clusterManagerIdentifier: clusterManagerId)
    Task {
      try? await eventDelegate?.didTapCluster(platformCluster)
    }
  }

  /// Returns the cluster manager identifier for given cluster.
  private func clusterManagerIdentifier(for cluster: GMUStaticCluster) -> String? {
    if let firstMarker = cluster.items.first as? GMSMarker {
      return clusterManagerIdentifierFromMarker(firstMarker)
    }
    return nil
  }
}

/// Holds objects that must be released on the main thread.
private final class MainThreadReleaseBox: @unchecked Sendable {
  private var objects: [AnyObject]?
  init(_ objects: [AnyObject]) { self.objects = objects }
  @MainActor func release() { objects = nil }
}
