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
    let satellite: Bool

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
        if satellite != (map.preferredConfiguration is MKHybridMapConfiguration) {
            if satellite {
                map.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .realistic)
            } else {
                map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .realistic)
            }
        }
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
        private enum Framing {
            case center, measure, verify, following
        }

        private static let defaultCameraDistance: CLLocationDistance = 520
        private static let cameraPitch: CGFloat = 50
        private static let riderAnchor: CGFloat = 0.74
        private weak var map: MKMapView?
        private var frames: CADisplayLink?
        private var route: MKPolyline?
        private var routeCasing: MKPolyline?
        private var destination: MKPointAnnotation?
        private let rider = MKPointAnnotation()

        private var position: MKMapPoint?
        private var heading = 0.0
        private var arrowHeading = 0.0
        private var targetPosition: MKMapPoint?
        private var targetHeading = 0.0
        private var targetArrowHeading = 0.0
        private var lastFrame = 0.0
        private var pinchViewport: CGSize?
        private var pinchDistance: CLLocationDistance?
        private var zoomResetRequest = 0
        private var framing = Framing.center
        private var measureAfter = 0.0
        private var lookAheadRatio = 0.0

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
            framing = .center
            // MapKit's screen projection can lag the new bounds during rotation.
            measureAfter = CACurrentMediaTime() + 0.25
            resumeFrames()
        }

        private func resumeFrames() {
            guard frames?.isPaused == true else { return }
            lastFrame = 0
            frames?.isPaused = false
        }

        func update(route: MKPolyline?, destination coordinate: CLLocationCoordinate2D?, location: CLLocation?,
                    compass: CLLocationDirection?, followsHeading: Bool, reduceMotion: Bool, zoomResetRequest: Int) {
            guard let map else { return }
            let resetsZoom = self.zoomResetRequest != zoomResetRequest
            if resetsZoom {
                self.zoomResetRequest = zoomResetRequest
                pinchDistance = nil
                framing = .center
            }
            if self.route !== route {
                if let previous = self.route { map.removeOverlay(previous) }
                if let routeCasing { map.removeOverlay(routeCasing) }
                self.route = route
                routeCasing = nil
                if let route {
                    let casing = MKPolyline(points: route.points(), count: route.pointCount)
                    routeCasing = casing
                    map.addOverlays([casing, route], level: .aboveRoads)
                }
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

            if position == nil || reduceMotion {
                if pinchViewport != nil, !resetsZoom { return }
                let firstFix = position == nil
                position = point
                heading = targetHeading
                arrowHeading = targetArrowHeading
                if firstFix {
                    rider.coordinate = point.coordinate
                    map.addAnnotation(rider)
                }
                if framing == .following {
                    applyCamera(on: map, at: point)
                    frames?.isPaused = true
                    lastFrame = 0
                    return
                }
            }
            resumeFrames()
        }

        @objc private func frame(_ link: CADisplayLink) {
            if pinchViewport != nil {
                lastFrame = 0
                return
            }
            guard let position, let targetPosition, let map, !map.bounds.isEmpty else { link.isPaused = true; return }
            let dt = lastFrame == 0 ? link.duration : min(0.10, link.timestamp - lastFrame)
            lastFrame = link.timestamp
            let amount = 1 - exp(-dt / 0.22)
            let turn = delta(heading, targetHeading)
            let arrowTurn = delta(arrowHeading, targetArrowHeading)
            let remaining = position.distance(to: targetPosition)
            let needsFraming = framing == .center || framing == .verify ||
                (framing == .measure && link.timestamp >= measureAfter)
            let changedCamera = needsFraming || abs(turn) > 0.08 || remaining > 0.25
            let changedArrow = abs(arrowTurn) > 0.08
            guard changedCamera || changedArrow else {
                link.isPaused = framing == .following
                return
            }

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
            case .began:
                pinchViewport = map?.bounds.size
            case .ended, .cancelled, .failed:
                guard let viewport = pinchViewport else { return }
                pinchViewport = nil
                if let map, viewport == map.bounds.size {
                    let distance = map.camera.centerCoordinateDistance
                    if distance.isFinite, distance > 0 { pinchDistance = distance }
                }
                framing = .center
                resumeFrames()
            default:
                break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        private func applyCamera(on map: MKMapView, at position: MKMapPoint) {
            // Center first, measure on a later frame, and confirm the rider is in view before following.
            switch framing {
            case .center:
                lookAheadRatio = 0
                framing = .measure
            case .measure:
                if CACurrentMediaTime() >= measureAfter {
                    lookAheadRatio = measureLookAhead(on: map)
                    framing = lookAheadRatio > 0 ? .verify : .following
                }
            case .verify:
                let point = map.convert(rider.coordinate, toPointTo: map)
                if !map.bounds.insetBy(dx: 12, dy: 12).contains(point) {
                    lookAheadRatio = 0
                }
                framing = .following
            case .following:
                break
            }

            rider.coordinate = position.coordinate
            let distance = pinchDistance ?? Self.defaultCameraDistance
            let radians = heading * .pi / 180
            let world = MKMapRect.world
            let offset = distance * lookAheadRatio * MKMapPointsPerMeterAtLatitude(position.coordinate.latitude)
            let x = (position.x + offset * sin(radians) + world.width).truncatingRemainder(dividingBy: world.width)
            let y = min(world.maxY, max(world.minY, position.y - offset * cos(radians)))
            let center = MKMapPoint(x: x, y: y).coordinate
            map.setCamera(MKMapCamera(lookingAtCenter: center, fromDistance: distance,
                                      pitch: Self.cameraPitch, heading: heading), animated: false)
            orientArrow(in: map)
        }

        private func measureLookAhead(on map: MKMapView) -> Double {
            let bounds = map.bounds
            let anchorY = max(bounds.midY, min(bounds.minY + bounds.height * Self.riderAnchor, bounds.maxY - 28))
            let centerScreen = CGPoint(x: bounds.midX, y: bounds.midY)
            let center = map.convert(centerScreen, toCoordinateFrom: map)
            let anchor = map.convert(CGPoint(x: bounds.midX, y: anchorY), toCoordinateFrom: map)
            guard CLLocationCoordinate2DIsValid(center), CLLocationCoordinate2DIsValid(anchor) else { return 0 }

            let centerLocation = CLLocation(latitude: center.latitude, longitude: center.longitude)
            let anchorLocation = CLLocation(latitude: anchor.latitude, longitude: anchor.longitude)
            let ratio = centerLocation.distance(from: anchorLocation) / map.camera.centerCoordinateDistance
            guard ratio.isFinite else { return 0 }
            // Cap the shift even if MapKit returns an unusually wide projection during a transition.
            return min(ratio, 0.5)
        }

        private func orientArrow(in map: MKMapView) {
            guard let marker = map.view(for: rider) as? RiderView else { return }
            marker.arrow.transform = CGAffineTransform(rotationAngle: (delta(heading, arrowHeading)) * .pi / 180)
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
            let isCasing = line === routeCasing
            renderer.strokeColor = isCasing ? UIColor.white : UIColor.systemBlue
            renderer.lineWidth = isCasing ? 14 : 10
            renderer.lineJoin = .round
            renderer.lineCap = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard annotation === rider else { return nil }
            let marker = RiderView(annotation: annotation, reuseIdentifier: "BikeNavRider")
            marker.arrow.transform = CGAffineTransform(rotationAngle: (delta(heading, arrowHeading)) * .pi / 180)
            return marker
        }
    }

    private final class RiderView: MKAnnotationView {
        let arrow = UIImageView(image: UIImage(systemName: NavigationMap.arrow,
                                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 23, weight: .semibold)))

        override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
            super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
            bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
            backgroundColor = .systemBlue
            layer.cornerRadius = 22
            layer.borderWidth = 2
            layer.borderColor = UIColor.white.cgColor
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.25
            layer.shadowRadius = 2
            layer.shadowOffset = CGSize(width: 0, height: 1)
            arrow.tintColor = .systemBlue
            arrow.contentMode = .center
            arrow.frame = bounds.insetBy(dx: -16, dy: -16)
            arrow.contentMode = .top
            arrow.image = UIImage(systemName: "location.north.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .bold))
            arrow.layer.shadowColor = UIColor.white.cgColor
            arrow.layer.shadowOpacity = 1
            arrow.layer.shadowRadius = 2
            arrow.layer.shadowOffset = .zero
            addSubview(arrow)
            let bike = UIImageView(image: UIImage(systemName: "bicycle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)))
            bike.tintColor = .white
            bike.frame = bounds
            bike.contentMode = .center
            addSubview(bike)
            displayPriority = .required
            zPriority = .max
            isAccessibilityElement = true
            accessibilityLabel = "Current location"
        }

        required init?(coder: NSCoder) { return nil }
    }
}
