/// Куб подбора [0; 1]⁵ (спека 2026-12-07, §4.4.1): u_i = (g_i − lo_i)/(hi_i − lo_i) по `EQConstants.lineAxes`.
/// Порядок осей везде один: бас, тепло, присутствие, верх, воздух.
public enum LineCube {
    public static let dimensions = 5
    /// Нейтраль u0 = (0,4; 0,5; 0,5; 0,5; 0,5).
    public static let neutral: [Double] = unit([0, 0, 0, 0, 0])

    public static func unit(_ db: [Double]) -> [Double] {
        zip(db, EQConstants.lineAxes).map { ($0 - $1.range.lowerBound) / ($1.range.upperBound - $1.range.lowerBound) }
    }

    public static func db(_ u: [Double]) -> [Double] {
        zip(u, EQConstants.lineAxes).map { $1.range.lowerBound + $0 * ($1.range.upperBound - $1.range.lowerBound) }
    }

    /// Секции 5 осей для усилений в dB (нулевая ось — тождество).
    public static func sections(_ db: [Double]) -> [Section] {
        zip(EQConstants.lineAxes, db).map { $0.section($1) }
    }
}
