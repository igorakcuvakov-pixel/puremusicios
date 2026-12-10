import Core

extension ArtistModel.Target {
    /// Исполнитель из списка трека (план 16): есть канал — страница по каналу, нет — поиск по имени.
    public init(_ credit: ArtistCredit) {
        if let browseID = credit.browseID {
            self = .browseID(browseID, name: credit.name)
        } else {
            self = .name(credit.name)
        }
    }
}
