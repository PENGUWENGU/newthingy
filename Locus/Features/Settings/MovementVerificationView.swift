import CoreLocation
import SwiftUI

struct MovementVerificationView: View {
    @EnvironmentObject private var session: SpoofSession

    var body: some View {
        List {
            livePipelineSection
            protocolMatrixSection
            automatedSuiteSection
        }
        .navigationTitle("Telemetry & Verification")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var livePipelineSection: some View {
        Section {
            LabeledContent("Engine Target Speed") {
                Text("\(String(format: "%.1f", session.liveSpeedMPS * 2.236936)) mph")
                    .monospacedDigit()
            }
            LabeledContent("DVT Implied Speed (Δd/Δt)") {
                Text("\(String(format: "%.1f", session.derivedOSSpeedMPH)) mph")
                    .monospacedDigit()
            }
            if let obs = session.lastOSLocationSnapshot {
                LabeledContent("OS CLLocation.speed") {
                    if let mph = obs.speedMPH {
                        Text("\(String(format: "%.1f", mph)) mph")
                            .monospacedDigit()
                            .foregroundStyle(LocusTheme.statusGood)
                    } else {
                        Text("Unpopulated (-1 m/s)")
                            .foregroundStyle(LocusTheme.statusWarn)
                    }
                }
                LabeledContent("OS CLLocation.course") {
                    if obs.hasValidOSCourse {
                        Text("\(String(format: "%.0f", obs.courseDegrees))°")
                            .monospacedDigit()
                    } else {
                        Text("Unpopulated (-1°)")
                            .foregroundStyle(LocusTheme.statusWarn)
                    }
                }
                LabeledContent("OS CLLocation.timestamp") {
                    Text(obs.timestamp, style: .time)
                        .monospacedDigit()
                }
            } else {
                LabeledContent("OS CLLocationManager") {
                    Text("No fix observed yet")
                        .foregroundStyle(.secondary)
                }
            }
            LabeledContent("Recorded DVT Samples") {
                Text("\(session.pipelineAuditor.allSamples.count)")
                    .monospacedDigit()
            }
        } header: {
            Text("Live Pipeline Audit")
        } footer: {
            Text("Compares Locus's internal target MPH, the derived speed from actual (lat, lon) coordinates sent over DVT, and the raw CLLocation values delivered back by iOS locationd.")
        }
    }

    @ViewBuilder
    private var protocolMatrixSection: some View {
        Section {
            ForEach(OSLocationSupportMatrix.dvtLocationProperties) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.property)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(item.transmittedOverDVT ? "DVT Sent" : (item.supportedByIOSLocationManager ? "OS Synthesized" : "Hardware Only"))
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(item.transmittedOverDVT ? LocusTheme.statusGood : LocusTheme.statusWarn)
                    }
                    Text(item.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("DVT & OS Location Boundaries")
        } footer: {
            Text("Why Life360 speed/activity can differ: idevice's DVT location_simulation_set RPC transmits only (latitude, longitude). iOS locationd synthesizes timestamps, leaves Doppler speed/course unpopulated, and physical CoreMotion still reads device motion.")
        }
    }

    @ViewBuilder
    private var automatedSuiteSection: some View {
        Section {
            Button {
                SoundManager.play(.tap)
                session.runMovementVerificationSuite()
            } label: {
                Label("Run Stationary, Walking & Driving Self-Check", systemImage: "checkmark.shield.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(session.primaryAccentColor)
            }

            ForEach(session.selfCheckReports, id: \.scenarioName) { report in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: report.passed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(report.passed ? LocusTheme.statusGood : LocusTheme.danger)
                        Text(report.scenarioName)
                            .font(.subheadline.weight(.bold))
                        Spacer()
                        Text(report.passed ? "PASS" : "FAIL")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(report.passed ? LocusTheme.statusGood : LocusTheme.danger)
                    }
                    Text("Samples: \(report.sampleCount) • Dist: \(String(format: "%.1f", report.totalDisplacementMeters)) m • Derived Avg: \(String(format: "%.2f", report.meanDerivedMPH)) mph (Max \(String(format: "%.2f", report.maxDerivedMPH)) mph)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if !report.failureReasons.isEmpty {
                        Text(report.failureReasons.joined(separator: "; "))
                            .font(.caption)
                            .foregroundStyle(LocusTheme.danger)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Automated Trajectory Verification")
        } footer: {
            Text("Executes the production coordinate, speed, and RoutePlaybackState engine into a recording coordinate sink to verify continuous timestamps, valid coordinates, and target MPH without hardware DVT side effects.")
        }
    }
}
