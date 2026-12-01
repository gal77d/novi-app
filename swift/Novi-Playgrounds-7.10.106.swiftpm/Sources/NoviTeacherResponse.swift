import Foundation

struct NoviTeacherResponse: Generable {
    var resolvedQuestion: String
    var answer: String
}

struct NoviTeacherRepairResponse: Generable {
    var smallIdea: String
    var example: String
    var checkQuestion: String
}
