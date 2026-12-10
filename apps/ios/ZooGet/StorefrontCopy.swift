import Foundation

enum Language: String {
    case english = "en"
    case tamil = "ta"

    var alternateTitle: String { self == .english ? "தமிழ்" : "English" }
    var other: Self { self == .english ? .tamil : .english }

    func productName(_ product: Product) -> String {
        self == .english ? product.nameEn : product.nameTa
    }

    func price(_ paise: Int) -> String {
        (Decimal(paise) / 100).formatted(
            .currency(code: "INR")
                .locale(Locale(identifier: self == .english ? "en_IN" : "ta_IN"))
                .precision(.fractionLength(0...2))
        )
    }

    func category(_ category: Category) -> String {
        switch (self, category) {
        case (.english, .all): "All"
        case (.english, .pantry): "Pantry"
        case (.english, .produce): "Produce"
        case (.english, .household): "Household"
        case (.tamil, .all): "அனைத்தும்"
        case (.tamil, .pantry): "மளிகை"
        case (.tamil, .produce): "காய் கனி"
        case (.tamil, .household): "வீட்டு உபயோகம்"
        }
    }

    func locationStatus(_ status: LocationStatus) -> String {
        switch (self, status) {
        case (.english, .checking): "Checking your location…"
        case (.english, .preview): "Delivery checks will open once the city-center boundary is confirmed."
        case (.english, .permissionDenied): "Allow location access in Settings to check your area."
        case (.english, .inside): "You are in the configured delivery area."
        case (.english, .outside): "Delivery is unavailable at this location."
        case (.english, .failed): "Could not check your location. Try again."
        case (.tamil, .checking): "இருப்பிடம் சரிபார்க்கப்படுகிறது…"
        case (.tamil, .preview): "நகர மைய எல்லை உறுதியான பிறகு விநியோகப் பகுதியைச் சரிபார்க்கலாம்."
        case (.tamil, .permissionDenied): "உங்கள் பகுதியைச் சரிபார்க்க அமைப்புகளில் இருப்பிட அனுமதி அளியுங்கள்."
        case (.tamil, .inside): "உங்கள் இருப்பிடம் விநியோகப் பகுதிக்குள் உள்ளது."
        case (.tamil, .outside): "இந்த இருப்பிடத்திற்கு விநியோகம் இல்லை."
        case (.tamil, .failed): "இருப்பிடத்தைச் சரிபார்க்க முடியவில்லை. மீண்டும் முயலுங்கள்."
        }
    }

    var copy: StorefrontCopy { self == .english ? .english : .tamil }
}

struct StorefrontCopy {
    let area: String
    let preview: String
    let title: String
    let subtitle: String
    let checkLocation: String
    let catalog: String
    let search: String
    let add: String
    let remove: String
    let basket: String
    let subtotal: String
    let emptyBasket: String
    let orderingPaused: String
    let close: String
    let loading: String
    let loadError: String
    let retry: String
    let unavailable: String
    let emptyCatalog: String
    let emptySearch: String

    static let english = Self(
        area: "Ramanathapuram city center",
        preview: "Sample catalog",
        title: "Groceries for the city center",
        subtitle: "Browse everyday essentials for our first delivery area.",
        checkLocation: "Check my location",
        catalog: "Shop essentials",
        search: "Search groceries",
        add: "Add",
        remove: "Remove",
        basket: "Basket",
        subtotal: "Item subtotal",
        emptyBasket: "Your basket is empty.",
        orderingPaused: "Ordering is currently closed.",
        close: "Done",
        loading: "Loading the catalog…",
        loadError: "The catalog could not be loaded.",
        retry: "Try again",
        unavailable: "The storefront connection is unavailable.",
        emptyCatalog: "Products aren’t available yet.",
        emptySearch: "No items match your search."
    )

    static let tamil = Self(
        area: "இராமநாதபுரம் நகர மையம்",
        preview: "மாதிரி பட்டியல்",
        title: "நகர மையத்திற்கான மளிகை",
        subtitle: "எங்கள் முதல் விநியோகப் பகுதிக்கான அத்தியாவசியப் பொருட்களைப் பாருங்கள்.",
        checkLocation: "என் இருப்பிடத்தைச் சரிபார்",
        catalog: "அத்தியாவசியப் பொருட்கள்",
        search: "மளிகைப் பொருட்களைத் தேடுங்கள்",
        add: "சேர்",
        remove: "நீக்கு",
        basket: "கூடை",
        subtotal: "பொருட்களின் மொத்தம்",
        emptyBasket: "உங்கள் கூடை காலியாக உள்ளது.",
        orderingPaused: "தற்போது ஆர்டர்கள் ஏற்கப்படவில்லை.",
        close: "மூடு",
        loading: "பொருட்கள் ஏற்றப்படுகின்றன…",
        loadError: "பொருட்களை ஏற்ற முடியவில்லை.",
        retry: "மீண்டும் முயலுங்கள்",
        unavailable: "கடையுடன் இணைக்க முடியவில்லை.",
        emptyCatalog: "பொருட்கள் இன்னும் கிடைக்கவில்லை.",
        emptySearch: "உங்கள் தேடலுக்குப் பொருட்கள் கிடைக்கவில்லை."
    )
}
