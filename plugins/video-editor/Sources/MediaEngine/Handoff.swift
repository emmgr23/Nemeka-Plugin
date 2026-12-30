/// UN OBJET D'AVFOUNDATION CONFIÉ À LA FILE QUI S'EN SERT (25 décembre 2026). Un lecteur
/// ou un écrivain n'est touché que par une file à la fois, ce que le compilateur ne peut
/// pas voir : AVFoundation ne le déclare pas. Le dire ici, une fois, au lieu de laisser
/// trente avertissements en cacher un vrai.
struct Handoff<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
