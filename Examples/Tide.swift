import Foundation

// 深圳湾 · 清晨的拍摄计划
struct Frame {
    let subject: String
    let focalLength: Int
    let isFavorite: Bool
}

let roll = [
    Frame(subject: "海岸线", focalLength: 35, isFavorite: true),
    Frame(subject: "远处的桥", focalLength: 50, isFavorite: false),
    Frame(subject: "白鹭", focalLength: 85, isFavorite: true)
]

let picks = roll.filter { $0.isFavorite }
for frame in picks {
    print(frame.subject, frame.focalLength, "mm")
}
