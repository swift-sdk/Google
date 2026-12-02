import Foundation
import Google
import Primitives

public extension GoogleAnalytics {
    /// A Data API dimension or metric name (`date`, `sessionSourceMedium`,
    /// `sessions`, `customEvent:form_kind`).
    struct FieldName: CodableInvariant, Sendable, Hashable {
        public let raw: String

        public init(_ raw: String) throws(InvarianceFailure) {
            try Invariance([
                .predicate(
                    where: { value in
                        !value.isEmpty && value.count <= 128
                            && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == ":") }
                    },
                    on_failure: { _ in InvarianceViolation(FieldNameViolation()) }
                ),
            ]).require(raw)
            self.raw = raw
        }

        init(unchecked raw: String) {
            self.raw = raw
        }
    }

    /// `YYYY-MM-DD`, `today`, `yesterday` or `NdaysAgo`, as the Data API takes them.
    struct ReportDate: CodableInvariant, Sendable, Hashable {
        public let raw: String

        public init(_ raw: String) throws(InvarianceFailure) {
            try Invariance([
                .predicate(
                    where: { value in
                        if value == "today" || value == "yesterday" { return true }
                        if value.hasSuffix("daysAgo") {
                            let number = value.dropLast("daysAgo".count)
                            return !number.isEmpty && number.allSatisfy(\.isNumber)
                        }
                        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
                        return parts.map(\.count) == [4, 2, 2] && parts.allSatisfy { $0.allSatisfy(\.isNumber) }
                    },
                    on_failure: { _ in InvarianceViolation(ReportDateViolation()) }
                ),
            ]).require(raw)
            self.raw = raw
        }

        init(unchecked raw: String) {
            self.raw = raw
        }
    }

    struct ReportRequest: Sendable, Hashable {
        public var dimensions: [FieldName]
        public var metrics: [FieldName]
        public var from: ReportDate
        public var to: ReportDate
        /// Ordered by this dimension or metric; descending for metrics, ascending for dimensions.
        public var orderBy: FieldName?
        /// At most this many rows; all rows when nil.
        public var limit: Int?

        public init(
            dimensions: [FieldName],
            metrics: [FieldName],
            from: ReportDate? = nil,
            to: ReportDate? = nil,
            orderBy: FieldName? = nil,
            limit: Int? = nil
        ) {
            self.dimensions = dimensions
            self.metrics = metrics
            // The last 28 complete days.
            self.from = from ?? .init(unchecked: "28daysAgo")
            self.to = to ?? .init(unchecked: "yesterday")
            self.orderBy = orderBy
            self.limit = limit
        }
    }

    struct Report: Sendable, Hashable {
        public struct Row: Sendable, Hashable {
            public let dimensions: [String]
            public let metrics: [String]
        }

        public let dimensions: [String]
        public let metrics: [String]
        public let rows: [Row]
        /// Rows Google has for the request, including any beyond `limit`.
        public let rowCount: Int
        /// The data was sampled or thresholded (GA4 hides small counts with Google signals on).
        public let thresholded: Bool
    }

    /// GA4 Data API, read-only.
    actor Data {
        public static let base = URL(string: "https://analyticsdata.googleapis.com/v1beta")!
        /// Rows per request; the API allows up to 250 000.
        public static let pageSize = 10_000

        private let google: Google.Client

        public init(_ google: Google.Client) {
            self.google = google
        }

        public func report(_ request: ReportRequest, property: PropertyName) async throws -> Report {
            var rows: [Report.Row] = []
            var offset = 0
            var first: RunReportResponse?
            while true {
                let wanted = request.limit.map { min($0 - rows.count, Self.pageSize) } ?? Self.pageSize
                let response = try await google.send(
                    Google.Request(
                        .post,
                        base: Self.base,
                        path: "/\(property.raw):runReport",
                        body: try JSONEncoder().encode(RunReportBody(request, offset: offset, limit: wanted)),
                        scopes: [.analyticsReadonly],
                        idempotent: true
                    ),
                    as: RunReportResponse.self
                )
                if first == nil {
                    first = response
                }
                let page = (response.rows ?? []).map {
                    Report.Row(dimensions: ($0.dimensionValues ?? []).map { $0.value ?? "" }, metrics: ($0.metricValues ?? []).map { $0.value ?? "" })
                }
                rows += page
                offset += page.count
                let total = response.rowCount ?? 0
                if page.isEmpty || offset >= total || request.limit.map({ rows.count >= $0 }) == true {
                    break
                }
            }
            return Report(
                dimensions: first?.dimensionHeaders?.compactMap(\.name) ?? request.dimensions.map(\.raw),
                metrics: first?.metricHeaders?.compactMap(\.name) ?? request.metrics.map(\.raw),
                rows: rows,
                rowCount: first?.rowCount ?? rows.count,
                thresholded: first?.metadata?.subjectToThresholding == true || first?.metadata?.dataLossFromOtherRow == true
            )
        }
    }
}

private struct FieldNameViolation: InvarianceReason {
    var code: InvarianceCode { .custom("google.analytics.invalid_field_name") }
    var message: String { "Expected a GA4 dimension or metric name: letters, digits, _ and :." }
}

private struct ReportDateViolation: InvarianceReason {
    var code: InvarianceCode { .custom("google.analytics.invalid_date") }
    var message: String { "Expected YYYY-MM-DD, today, yesterday or NdaysAgo." }
}

struct RunReportBody: Encodable {
    struct Range: Encodable {
        let startDate: String
        let endDate: String
    }

    struct Name: Encodable {
        let name: String
    }

    struct OrderBy: Encodable {
        struct Dimension: Encodable { let dimensionName: String }
        struct Metric: Encodable { let metricName: String }

        let dimension: Dimension?
        let metric: Metric?
        let desc: Bool
    }

    let dateRanges: [Range]
    let dimensions: [Name]
    let metrics: [Name]
    let orderBys: [OrderBy]?
    let limit: String
    let offset: String

    init(_ request: GoogleAnalytics.ReportRequest, offset: Int, limit: Int) {
        dateRanges = [.init(startDate: request.from.raw, endDate: request.to.raw)]
        dimensions = request.dimensions.map { .init(name: $0.raw) }
        metrics = request.metrics.map { .init(name: $0.raw) }
        orderBys = request.orderBy.map { field in
            if request.metrics.contains(field) {
                return [OrderBy(dimension: nil, metric: .init(metricName: field.raw), desc: true)]
            }
            return [OrderBy(dimension: .init(dimensionName: field.raw), metric: nil, desc: false)]
        }
        self.limit = String(limit)
        self.offset = String(offset)
    }
}

struct RunReportResponse: Decodable, Sendable {
    struct Header: Decodable, Sendable { let name: String? }
    struct Value: Decodable, Sendable { let value: String? }
    struct Row: Decodable, Sendable {
        let dimensionValues: [Value]?
        let metricValues: [Value]?
    }
    struct Metadata: Decodable, Sendable {
        let subjectToThresholding: Bool?
        let dataLossFromOtherRow: Bool?
    }

    let dimensionHeaders: [Header]?
    let metricHeaders: [Header]?
    let rows: [Row]?
    let rowCount: Int?
    let metadata: Metadata?
}
