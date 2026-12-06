import MapKit
import SwiftUI
import UIKit

struct NavigationMap: UIViewRepresentable {
    static let arrow = "location.fill"

    let route: MKPolyline?
    let destination: CLLocationCoordinate2D?
    let location: CLLocation?
    let compass: CLLocationDirection?
    let followsHeading: Bool
    let reduceMotion: Bool
    let zoomResetRequest: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = NavigationMapView()
        map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .realistic)
        map.showsCompass = true
        map.showsScale = true
        let coordinator = context.coordinator
        coordinator.attach(to: map)
        map.onSizeChange = { [weak coordinator] in coordinator?.mapDidResize() }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.update(route: route, destination: destination, location: location,
                                   compass: compass, followsHeading: followsHeading, reduceMotion: reduceMotion,
                                   zoomResetRequest: zoomResetRequest)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        coordinator.stop()
        map.delegate = nil
    }

    private final class NavigationMapView: MKMapView {
        var onSizeChange: (() -> Void)?
        private var lastSize = CGSize.zero

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != lastSize else { return }
            lastSize = bounds.size
            onSizeChange?()
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        private static let defaultCameraDistance: CLLocationDistance = 520
        private static let cameraPitch: CGFloat = 50
        private static let riderAnchor: CGFloat = 0.85
        private weak var map: MKMapView?
        private var frames: CADisplayLink?
        private var route: MKPolyline?
        private var destination: MKPointAnnotation?
        private let rider = MKPointAnnotation()

        private var position: MKMapPoint?
        private var heading = 0.0
        private var arrowHeading = 0.0
        private var targetPosition: MKMapPoint?
        private var targetHeading = 0.0
        private var targetArrowHeading = 0.0
        private var lastFrame = 0.0
        private var isPinching = false
        private var keepsPinchZoom = false
        private var zoomResetRequest = 0
        private var lookAheadRatio: Double?

        func attach(to map: MKMapView) {
            self.map = map
            map.delegate = self
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(trackPinch(_:)))
            pinch.delegate = self
            pinch.cancelsTouchesInView = false
            map.addGestureRecognizer(pinch)
            rider.title = "Current location"
            let frames = CADisplayLink(target: self, selector: #selector(frame(_:)))
            frames.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            frames.add(to: .main, forMode: .common)
            frames.isPaused = true
            self.frames = frames
        }

        func stop() {
            frames?.invalidate()
            frames = nil
        }

        func mapDidResize() {
            lookAheadRatio = nil
            guard !isPinching, let map, let position else { return }
            applyCamera(on: map, at: position)
        }

        func update(route: MKPolyline?, destination coordinate: CLLocationCoordinate2D?, location: CLLocation?,
                    compass: CLLocationDirection?, followsHeading: Bool, reduceMotion: Bool, zoomResetRequest: Int) {
            guard let map else { return }
            let resetsZoom = self.zoomResetRequest != zoomResetRequest
            if resetsZoom {
                self.zoomResetRequest = zoomResetRequest
                keepsPinchZoom = false
            }
            if self.route !== route {
                if let previous = self.route { map.removeOverlay(previous) }
                self.route = route
                if let route { map.addOverlay(route, level: .aboveRoads) }
            }
            if let coordinate {
                if let destination {
                    if destination.coordinate.latitude != coordinate.latitude ||
                        destination.coordinate.longitude != coordinate.longitude {
                        destination.coordinate = coordinate
                    }
                } else {
                    let pin = MKPointAnnotation()
                    pin.coordinate = coordinate
                    pin.title = "Destination"
                    destination = pin
                    map.addAnnotation(pin)
                }
            }

            guard let location else { return }
            let course = location.course >= 0 && location.speed > 1 ? location.course : nil
            let deviceHeading = compass ?? course ?? targetArrowHeading
            let arrowDirection = course ?? deviceHeading
            let cameraDirection = followsHeading ? deviceHeading : 0
            let point = MKMapPoint(location.coordinate)

            // Suppress very small changes in the source readings, then move the
            // rendered camera on display frames rather than at sensor intervals.
            if position == nil || abs(delta(targetHeading, cameraDirection)) >= 1.5 || !followsHeading {
                targetHeading = cameraDirection
            }
            if position == nil || abs(delta(targetArrowHeading, arrowDirection)) >= 1.5 {
                targetArrowHeading = arrowDirection
            }
            targetPosition = point

            if resetsZoom, !reduceMotion, let position {
                applyCamera(on: map, at: position)
            }

            if position == nil || reduceMotion {
                if isPinching, !resetsZoom { return }
                let firstFix = position == nil
                position = point
                heading = targetHeading
                arrowHeading = targetArrowHeading
                if firstFix {
                    rider.coordinate = point.coordinate
                    map.addAnnotation(rider)
                }
                applyCamera(on: map, at: point)
                frames?.isPaused = true
                lastFrame = 0
            } else if frames?.isPaused == true {
                lastFrame = 0
                frames?.isPaused = false
            }
        }

        @objc private func frame(_ link: CADisplayLink) {
            if isPinching {
                lastFrame = 0
                return
            }
            guard let position, let targetPosition, let map else { link.isPaused = true; return }
            let dt = lastFrame == 0 ? link.duration : min(0.10, link.timestamp - lastFrame)
            lastFrame = link.timestamp
            let amount = 1 - exp(-dt / 0.22)
            let turn = delta(heading, targetHeading)
            let arrowTurn = delta(arrowHeading, targetArrowHeading)
            let remaining = position.distance(to: targetPosition)
            let changedCamera = abs(turn) > 0.08 || remaining > 0.25
            let changedArrow = abs(arrowTurn) > 0.08
            guard changedCamera || changedArrow else { link.isPaused = true; return }

            heading = normalized(heading + turn * amount)
            arrowHeading = normalized(arrowHeading + arrowTurn * amount)
            if changedCamera {
                let world = MKMapRect.world.width
                var dx = targetPosition.x - position.x
                if abs(dx) > world / 2 { dx += dx > 0 ? -world : world }
                let x = (position.x + dx * amount + world).truncatingRemainder(dividingBy: world)
                let next = MKMapPoint(x: x, y: position.y + (targetPosition.y - position.y) * amount)
                self.position = next
                applyCamera(on: map, at: next)
            } else {
                orientArrow(in: map)
            }
        }

        @objc private func trackPinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began, .changed:
                isPinching = true
                keepsPinchZoom = true
            case .ended, .cancelled, .failed:
                let wasPinching = isPinching
                isPinching = false
                if wasPinching, let map, let position {
                    applyCamera(on: map, at: position)
                }
            default:
                break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        private func applyCamera(on map: MKMapView, at position: MKMapPoint) {
            rider.coordinate = position.coordinate
            guard !map.bounds.isEmpty else { return }
            // Read MapKit's current distance so heading and GPS updates keep the user's zoom.
            let distance = keepsPinchZoom ? map.camera.centerCoordinateDistance : Self.defaultCameraDistance
            if lookAheadRatio == nil {
                // Measure the 3D projection once per viewport size, then use a single camera update per frame.
                let reference = MKMapCamera(lookingAtCenter: position.coordinate, fromDistance: distance,
                                            pitch: Self.cameraPitch, heading: heading)
                map.setCamera(reference, animated: false)
                let bounds = map.bounds
                let anchorY = max(bounds.midY, min(bounds.minY + bounds.height * Self.riderAnchor, bounds.maxY - 28))
                let center = map.convert(CGPoint(x: bounds.midX, y: bounds.midY), toCoordinateFrom: map)
                let anchor = map.convert(CGPoint(x: bounds.midX, y: anchorY), toCoordinateFrom: map)
                if CLLocationCoordinate2DIsValid(center), CLLocationCoordinate2DIsValid(anchor) {
                    let centerLocation = CLLocation(latitude: center.latitude, longitude: center.longitude)
                    let anchorLocation = CLLocation(latitude: anchor.latitude, longitude: anchor.longitude)
                    let ratio = centerLocation.distance(from: anchorLocation) / map.camera.centerCoordinateDistance
                    if ratio.isFinite, ratio > 0 { lookAheadRatio = ratio }
                }
            }

            let radians = heading * .pi / 180
            let world = MKMapRect.world
            let offset = distance * (lookAheadRatio ?? 0) * MKMapPointsPerMeterAtLatitude(position.coordinate.latitude)
            let x = (position.x + offset * sin(radians) + world.width).truncatingRemainder(dividingBy: world.width)
            let y = min(world.maxY, max(world.minY, position.y - offset * cos(radians)))
            let center = MKMapPoint(x: x, y: y).coordinate
            map.setCamera(MKMapCamera(lookingAtCenter: center, fromDistance: distance,
                                      pitch: Self.cameraPitch, heading: heading), animated: false)
            orientArrow(in: map)
        }

        private func orientArrow(in map: MKMapView) {
            guard let marker = map.view(for: rider) as? RiderView else { return }
            marker.arrow.transform = CGAffineTransform(rotationAngle: (delta(heading, arrowHeading) - 45) * .pi / 180)
        }

        private func delta(_ from: Double, _ to: Double) -> Double {
            (to - from + 540).truncatingRemainder(dividingBy: 360) - 180
        }

        private func normalized(_ degrees: Double) -> Double {
            (degrees + 360).truncatingRemainder(dividingBy: 360)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.strokeColor = .systemBlue
            renderer.lineWidth = 6
            renderer.lineJoin = .round
            renderer.lineCap = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard annotation === rider else { return nil }
            let marker = RiderView(annotation: annotation, reuseIdentifier: "BikeNavRider")
            marker.arrow.transform = CGAffineTransform(rotationAngle: (delta(heading, arrowHeading) - 45) * .pi / 180)
            return marker
        }
    }

    private final class RiderView: MKAnnotationView {
        let arrow = UIImageView(image: UIImage(systemName: NavigationMap.arrow,
                                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 23, weight: .semibold)))

        override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
            super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
            bounds = CGRect(x: 0, y: 0, width: 34, height: 34)
            backgroundColor = .white
            layer.cornerRadius = 17
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.25
            layer.shadowRadius = 2
            layer.shadowOffset = CGSize(width: 0, height: 1)
            arrow.tintColor = .systemBlue
            arrow.contentMode = .center
            arrow.frame = bounds
            addSubview(arrow)
            displayPriority = .required
            zPriority = .max
            isAccessibilityElement = true
            accessibilityLabel = "Current location"
        }

        required init?(coder: NSCoder) { return nil }
    }
}
