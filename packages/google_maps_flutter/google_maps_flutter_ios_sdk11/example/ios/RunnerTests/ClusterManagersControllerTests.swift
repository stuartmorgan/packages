// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import Flutter
import GoogleMaps
import GoogleMapsUtils
import ObjectiveC
import Testing

@testable import google_maps_flutter_ios_sdk11

@MainActor struct ClusterManagersControllerTests {

  @Test func clustering() throws {
    let frame = CGRect(x: 0, y: 0, width: 100, height: 100)

    let mapViewOptions = GMSMapViewOptions()
    mapViewOptions.frame = frame
    mapViewOptions.camera = GMSCameraPosition(latitude: 0, longitude: 0, zoom: 0)

    let mapView = PartiallyMockedMapView(options: mapViewOptions)
    let eventHandler = TestMapEventHandler()

    let clusterManagersController = ClusterManagersController(
      mapView: mapView,
      eventDelegate: eventHandler
    )

    let markersController = MarkersController(
      mapView: mapView,
      eventDelegate: eventHandler,
      clusterManagersController: clusterManagersController,
      assetProvider: TestAssetProvider(),
      markerType: .marker
    )

    // Add cluster managers.
    let clusterManagerId = "cm"
    let clusterManagerToAdd = PlatformClusterManager(identifier: clusterManagerId)
    clusterManagersController.add([clusterManagerToAdd])

    // Verify that cluster managers are available
    var clusterManager = clusterManagersController.clusterManager(withIdentifier: clusterManagerId)
    #expect(clusterManager != nil)

    // Add markers
    let markerId1 = "m1"
    let markerId2 = "m2"

    let zeroPoint = PlatformPoint(x: 0, y: 0)
    let zeroLatLng = PlatformLatLng(latitude: 0, longitude: 0)
    let bitmap = PlatformBitmapDefaultMarker(hue: 0)
    let infoWindow = PlatformInfoWindow(
      title: "Info",
      snippet: nil,
      anchor: zeroPoint
    )
    let marker1 = PlatformMarker(
      alpha: 1,
      anchor: zeroPoint,
      consumeTapEvents: false,
      draggable: false,
      flat: false,
      icon: bitmap,
      infoWindow: infoWindow,
      position: zeroLatLng,
      rotation: 0,
      visible: true,
      zIndex: 1,
      markerId: markerId1,
      clusterManagerId: clusterManagerId,
      collisionBehavior: nil
    )
    let marker2 = PlatformMarker(
      alpha: 1,
      anchor: zeroPoint,
      consumeTapEvents: false,
      draggable: false,
      flat: false,
      icon: bitmap,
      infoWindow: infoWindow,
      position: zeroLatLng,
      rotation: 0,
      visible: true,
      zIndex: 1,
      markerId: markerId2,
      clusterManagerId: clusterManagerId,
      collisionBehavior: nil
    )

    markersController.add([marker1, marker2])

    // Invoke clustering
    clusterManagersController.invokeClusteringForEachClusterManager()

    // Verify that the markers were added to the cluster manager
    let clusters1 = try clusterManagersController.clusters(withIdentifier: clusterManagerId)
    let targetCluster = try #require(
      clusters1.first(where: { $0.clusterManagerId == clusterManagerId })
    )
    #expect(targetCluster.markerIds.count == 2)
    #expect(targetCluster.markerIds.contains(markerId1))
    #expect(targetCluster.markerIds.contains(markerId2))

    markersController.removeMarkers(withIdentifiers: [markerId2])

    // Verify that the marker2 is removed from the clusterManager
    let clusters2 = try clusterManagersController.clusters(withIdentifier: clusterManagerId)
    let targetCluster2 = try #require(
      clusters2.first(where: { $0.clusterManagerId == clusterManagerId })
    )
    #expect(targetCluster2.markerIds.count == 1)
    #expect(targetCluster2.markerIds.contains(markerId1))

    markersController.removeMarkers(withIdentifiers: [markerId1])

    // Verify that all markers are removed from clusterManager
    let clusters3 = try clusterManagersController.clusters(withIdentifier: clusterManagerId)
    #expect(clusters3.count == 0)

    // Remove cluster manager
    clusterManagersController.removeClusterManagers(withIdentifiers: [clusterManagerId])

    // Verify that the cluster manager is removed
    clusterManager = clusterManagersController.clusterManager(withIdentifier: clusterManagerId)
    #expect(clusterManager == nil)
  }

  private func clusterMarkers() -> [PlatformMarker] {
    let zeroPoint = PlatformPoint(x: 0, y: 0)
    return ["m1", "m2"].map { markerId in
      PlatformMarker(
        alpha: 1,
        anchor: zeroPoint,
        consumeTapEvents: false,
        draggable: false,
        flat: false,
        icon: PlatformBitmapDefaultMarker(hue: 0),
        infoWindow: PlatformInfoWindow(title: "Info", snippet: nil, anchor: zeroPoint),
        position: PlatformLatLng(latitude: 0, longitude: 0),
        rotation: 0,
        visible: true,
        zIndex: 1,
        markerId: markerId,
        clusterManagerId: "cm",
        collisionBehavior: nil
      )
    }
  }

  @Test func clusterTapInFlightDoesNotReleaseClusterManagersOffMainThread() async throws {
    let mapViewOptions = GMSMapViewOptions()
    mapViewOptions.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
    mapViewOptions.camera = GMSCameraPosition(latitude: 0, longitude: 0, zoom: 0)
    let mapView = PartiallyMockedMapView(options: mapViewOptions)
    let eventHandler = SuspendingClusterTapHandler()
    let threadRecorder = ReleaseThreadRecorder()

    let box = ClusterManagersControllerBox(
      ClusterManagersController(mapView: mapView, eventDelegate: eventHandler))
    do {
      let controller = try #require(box.controller)
      let markersController = MarkersController(
        mapView: mapView,
        eventDelegate: eventHandler,
        clusterManagersController: controller,
        assetProvider: TestAssetProvider(),
        markerType: .marker
      )
      controller.add([PlatformClusterManager(identifier: "cm")])
      markersController.add(clusterMarkers())
      controller.invokeClusteringForEachClusterManager()
      let manager = try #require(controller.clusterManager(withIdentifier: "cm"))
      objc_setAssociatedObject(
        manager, &releaseThreadRecorderKey, ReleaseThreadSentinel(threadRecorder),
        .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
      let cluster = try #require(manager.algorithm.clusters(atZoom: 0).first as? GMUStaticCluster)
      controller.didTap(cluster)
    }

    // The Dart callback for the tap is still pending, so the tap's Task is now the only owner of
    // the controller. When it finishes on a background thread it must not release the cluster
    // managers there.
    await eventHandler.waitForTapToStart()
    box.controller = nil
    eventHandler.finishTap()
    let deadline = Date().addingTimeInterval(5)
    while threadRecorder.releasedOnMainThread == nil && Date() < deadline {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(threadRecorder.releasedOnMainThread == true)
  }

  @Test func backgroundDeinitReleasesClusterManagersOnMainThread() async throws {
    let mapViewOptions = GMSMapViewOptions()
    mapViewOptions.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
    mapViewOptions.camera = GMSCameraPosition(latitude: 0, longitude: 0, zoom: 0)
    let mapView = PartiallyMockedMapView(options: mapViewOptions)
    let eventHandler = TestMapEventHandler()
    let threadRecorder = ReleaseThreadRecorder()

    let box = ClusterManagersControllerBox(
      ClusterManagersController(mapView: mapView, eventDelegate: eventHandler))
    do {
      let controller = try #require(box.controller)
      let markersController = MarkersController(
        mapView: mapView,
        eventDelegate: eventHandler,
        clusterManagersController: controller,
        assetProvider: TestAssetProvider(),
        markerType: .marker
      )
      controller.add([PlatformClusterManager(identifier: "cm")])
      let markers = clusterMarkers()
      markersController.add(markers)
      controller.invokeClusteringForEachClusterManager()
      let manager = try #require(controller.clusterManager(withIdentifier: "cm"))
      objc_setAssociatedObject(
        manager, &releaseThreadRecorderKey, ReleaseThreadSentinel(threadRecorder),
        .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    // Releasing the controller off the main thread must not release the cluster managers there:
    // doing so removes their markers from the map, which the Google Maps SDK only allows on the
    // main thread.
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      DispatchQueue.global().async {
        #expect(!Thread.isMainThread)
        box.controller = nil
        continuation.resume()
      }
    }
    let deadline = Date().addingTimeInterval(5)
    while threadRecorder.releasedOnMainThread == nil && Date() < deadline {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(threadRecorder.releasedOnMainThread == true)
  }
}

private final class ClusterManagersControllerBox: @unchecked Sendable {
  var controller: ClusterManagersController?
  init(_ controller: ClusterManagersController) { self.controller = controller }
}

private final class ReleaseThreadRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Bool?
  var releasedOnMainThread: Bool? {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
  func record(_ isMain: Bool) {
    lock.lock()
    value = isMain
    lock.unlock()
  }
}

/// Records the thread it is deallocated on; attached to an object to observe where it is released.
private final class ReleaseThreadSentinel {
  private let recorder: ReleaseThreadRecorder
  init(_ recorder: ReleaseThreadRecorder) { self.recorder = recorder }
  deinit { recorder.record(Thread.isMainThread) }
}

nonisolated(unsafe) private var releaseThreadRecorderKey: UInt8 = 0

/// Suspends the cluster tap callback until the test lets it finish.
private final class SuspendingClusterTapHandler: TestMapEventHandler, @unchecked Sendable {
  private let lock = NSLock()
  private var started = false
  private var finished = false
  private var continuation: CheckedContinuation<Void, Never>?

  override func didTapCluster(_ clusterArg: PlatformCluster) async throws {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      lock.lock()
      started = true
      if finished {
        lock.unlock()
        continuation.resume()
      } else {
        self.continuation = continuation
        lock.unlock()
      }
    }
  }

  func waitForTapToStart() async {
    while true {
      lock.lock()
      let didStart = started
      lock.unlock()
      if didStart { return }
      try? await Task.sleep(nanoseconds: 1_000_000)
    }
  }

  func finishTap() {
    lock.lock()
    finished = true
    let pending = continuation
    continuation = nil
    lock.unlock()
    pending?.resume()
  }
}
