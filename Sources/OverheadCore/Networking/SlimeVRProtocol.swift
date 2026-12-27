import FlatBuffers
import Foundation
import simd

/// A tracker as SlimeVR Server reports it over SolarXR.
public struct ServerTracker: Sendable {
    public var deviceId: UInt8?
    public var trackerNum: UInt8
    public var displayName: String
    public var customName: String?
    public var bodyPart: SlimeBodyPart
    public var isOK: Bool
    public var isComputed: Bool
    public var position: SIMD3<Float>?
    public var rawRotation: simd_quatf?
    public var adjustedRotation: simd_quatf?
}

enum SolarXR {
    static func pollRequest() -> Data {
        var b = FlatBufferBuilder(initialSize: 256)
        let trackerMask = solarxr_protocol_data_feed_tracker_TrackerDataMask.createTrackerDataMask(
            &b, info: true, status: true, rotation: true, position: true, rotationReferenceAdjusted: true)
        let deviceMask = solarxr_protocol_data_feed_device_data_DeviceDataMask.createDeviceDataMask(
            &b, trackerDataOffset: trackerMask, deviceData: true)
        let configStart = solarxr_protocol_data_feed_DataFeedConfig.startDataFeedConfig(&b)
        solarxr_protocol_data_feed_DataFeedConfig.add(dataMask: deviceMask, &b)
        let config = solarxr_protocol_data_feed_DataFeedConfig.endDataFeedConfig(&b, start: configStart)
        let pollStart = solarxr_protocol_data_feed_PollDataFeed.startPollDataFeed(&b)
        solarxr_protocol_data_feed_PollDataFeed.add(config: config, &b)
        let poll = solarxr_protocol_data_feed_PollDataFeed.endPollDataFeed(&b, start: pollStart)
        let headerStart = solarxr_protocol_data_feed_DataFeedMessageHeader.startDataFeedMessageHeader(&b)
        solarxr_protocol_data_feed_DataFeedMessageHeader.add(messageType: .polldatafeed, &b)
        solarxr_protocol_data_feed_DataFeedMessageHeader.add(message: poll, &b)
        let header = solarxr_protocol_data_feed_DataFeedMessageHeader.endDataFeedMessageHeader(&b, start: headerStart)
        let vector = b.createVector(ofOffsets: [header])
        let start = solarxr_protocol_MessageBundle.startMessageBundle(&b)
        solarxr_protocol_MessageBundle.addVectorOf(dataFeedMsgs: vector, &b)
        let bundle = solarxr_protocol_MessageBundle.endMessageBundle(&b, start: start)
        b.finish(offset: bundle)
        return Data(b.sizedByteArray)
    }

    static func assignRequest(_ tracker: ServerTracker, part: SlimeBodyPart, name: String) -> Data {
        var b = FlatBufferBuilder(initialSize: 256)
        let nameOffset = b.create(string: name)
        let idStart = solarxr_protocol_datatypes_TrackerId.startTrackerId(&b)
        if let device = tracker.deviceId {
            solarxr_protocol_datatypes_TrackerId.add(deviceId: solarxr_protocol_datatypes_DeviceId(id: device), &b)
        }
        solarxr_protocol_datatypes_TrackerId.add(trackerNum: tracker.trackerNum, &b)
        let id = solarxr_protocol_datatypes_TrackerId.endTrackerId(&b, start: idStart)
        let requestStart = solarxr_protocol_rpc_AssignTrackerRequest.startAssignTrackerRequest(&b)
        solarxr_protocol_rpc_AssignTrackerRequest.add(trackerId: id, &b)
        solarxr_protocol_rpc_AssignTrackerRequest.add(bodyPosition: solarxr_protocol_datatypes_BodyPart(rawValue: part.rawValue) ?? .none_, &b)
        solarxr_protocol_rpc_AssignTrackerRequest.add(displayName: nameOffset, &b)
        let request = solarxr_protocol_rpc_AssignTrackerRequest.endAssignTrackerRequest(&b, start: requestStart)
        let headerStart = solarxr_protocol_rpc_RpcMessageHeader.startRpcMessageHeader(&b)
        solarxr_protocol_rpc_RpcMessageHeader.add(messageType: .assigntrackerrequest, &b)
        solarxr_protocol_rpc_RpcMessageHeader.add(message: request, &b)
        let header = solarxr_protocol_rpc_RpcMessageHeader.endRpcMessageHeader(&b, start: headerStart)
        let vector = b.createVector(ofOffsets: [header])
        let start = solarxr_protocol_MessageBundle.startMessageBundle(&b)
        solarxr_protocol_MessageBundle.addVectorOf(rpcMsgs: vector, &b)
        let bundle = solarxr_protocol_MessageBundle.endMessageBundle(&b, start: start)
        b.finish(offset: bundle)
        return Data(b.sizedByteArray)
    }

    /// Returns the trackers if this message is a data feed update, otherwise nil.
    static func trackers(in data: Data) -> [ServerTracker]? {
        var buffer = ByteBuffer(data: data)
        guard let bundle: solarxr_protocol_MessageBundle = try? getCheckedRoot(byteBuffer: &buffer) else { return nil }
        var result: [ServerTracker]?
        for i in 0..<bundle.dataFeedMsgsCount {
            guard let header = bundle.dataFeedMsgs(at: i), header.messageType == .datafeedupdate,
                  let update = header.message(type: solarxr_protocol_data_feed_DataFeedUpdate.self) else { continue }
            var list = result ?? []
            for d in 0..<update.devicesCount {
                guard let device = update.devices(at: d) else { continue }
                for t in 0..<device.trackersCount {
                    guard let data = device.trackers(at: t), let id = data.trackerId else { continue }
                    let info = data.info
                    func quat(_ q: solarxr_protocol_datatypes_math_Quat?) -> simd_quatf? {
                        q.map { simd_quatf(ix: $0.x, iy: $0.y, iz: $0.z, r: $0.w) }
                    }
                    list.append(ServerTracker(
                        deviceId: id.deviceId?.id, trackerNum: id.trackerNum,
                        displayName: info?.displayName ?? "", customName: info?.customName,
                        bodyPart: SlimeBodyPart(rawValue: info?.bodyPart.rawValue ?? 0) ?? .none,
                        isOK: data.status == .ok, isComputed: info?.isComputed ?? false,
                        position: data.position.map { [$0.x, $0.y, $0.z] },
                        rawRotation: quat(data.rotation), adjustedRotation: quat(data.rotationReferenceAdjusted)))
                }
            }
            result = list
        }
        return result
    }
}
