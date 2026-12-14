import Foundation

enum Language: String {
    case english = "en"
    case tamil = "ta"

    var alternateTitle: String { self == .english ? "தமிழ்" : "English" }
    var other: Self { self == .english ? .tamil : .english }

    func productName(_ product: Product) -> String {
        self == .english ? product.nameEn : product.nameTa
    }

    func packLabel(_ product: Product) -> String? {
        self == .english ? product.labelEn : product.labelTa
    }

    func printedMRP(_ paise: Int) -> String {
        self == .english ? "Printed MRP \(price(paise))" : "பொதியில் அச்சிட்ட அதிகபட்ச விலை \(price(paise))"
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

    var checkoutCopy: CheckoutCopy { self == .english ? .english : .tamil }

    func checkoutNotice(_ notice: CheckoutNotice) -> String {
        switch (self, notice) {
        case (.english, .checkoutClosed): "Stock holds are currently closed."
        case (.english, .outsideZone): "This location is outside the delivery area. Check your location again."
        case (.english, .invalidBasket): "Review your basket quantities and try again."
        case (.english, .invalidDeliveryAddress): deliveryAddressCopy.invalid
        case (.english, .stockUnavailable): "Some items are out of stock. Adjust the basket and try again."
        case (.english, .requestConflict): "This hold request changed. Check your basket and try again."
        case (.english, .reservationExpired): "The stock hold has expired. You can edit your basket or try another hold."
        case (.english, .holdExists): "You already have a stock hold. Release it or wait for it to expire before trying again."
        case (.english, .released): "Your stock hold was released."
        case (.tamil, .checkoutClosed): "தற்போது பொருட்களை ஒதுக்க முடியாது."
        case (.tamil, .outsideZone): "இந்த இருப்பிடம் விநியோகப் பகுதிக்கு வெளியே உள்ளது. இருப்பிடத்தை மீண்டும் சரிபாருங்கள்."
        case (.tamil, .invalidBasket): "கூடையில் உள்ள பொருட்களின் எண்ணிக்கையைச் சரிபார்த்து மீண்டும் முயலுங்கள்."
        case (.tamil, .invalidDeliveryAddress): deliveryAddressCopy.invalid
        case (.tamil, .stockUnavailable): "சில பொருட்கள் இருப்பில் இல்லை. கூடையை மாற்றி மீண்டும் முயலுங்கள்."
        case (.tamil, .requestConflict): "ஒதுக்கீட்டுக் கோரிக்கை மாறியுள்ளது. கூடையைச் சரிபார்த்து மீண்டும் முயலுங்கள்."
        case (.tamil, .reservationExpired): "ஒதுக்கீடு காலாவதியானது. கூடையை மாற்றலாம் அல்லது மீண்டும் ஒதுக்க முயலலாம்."
        case (.tamil, .holdExists): "ஏற்கெனவே ஒதுக்கீடு உள்ளது. அதை ரத்து செய்யுங்கள் அல்லது காலாவதியான பின் முயலுங்கள்."
        case (.tamil, .released): "உங்கள் ஒதுக்கீடு ரத்து செய்யப்பட்டது."
        }
    }
}

struct CheckoutCopy {
    let reserve: String
    let release: String
    let pending: String
    let until: String
    let signIn: String
    let location: String
    let retry: String
    let releaseFailed: String
    let session: String

    static let english = Self(
        reserve: "Hold basket items",
        release: "Release hold",
        pending: "Checking your stock hold…",
        until: "Reserved until",
        signIn: "Sign in to hold items.",
        location: "Check your location before holding items.",
        retry: "We couldn’t confirm the hold. Retry to check the same request.",
        releaseFailed: "We couldn’t confirm the release. Try again.",
        session: "Restore your sign-in in Account to manage the hold."
    )

    static let tamil = Self(
        reserve: "கூடைப் பொருட்களை ஒதுக்கு",
        release: "ஒதுக்கீட்டை ரத்து செய்",
        pending: "பொருட்களின் ஒதுக்கீட்டைச் சரிபார்க்கிறோம்…",
        until: "ஒதுக்கீடு முடியும் நேரம்",
        signIn: "பொருட்களை ஒதுக்க உள்நுழையுங்கள்.",
        location: "பொருட்களை ஒதுக்கும் முன் உங்கள் இருப்பிடத்தைச் சரிபாருங்கள்.",
        retry: "ஒதுக்கீட்டை உறுதிசெய்ய முடியவில்லை. அதே கோரிக்கையைச் சரிபார்க்க மீண்டும் முயலுங்கள்.",
        releaseFailed: "ஒதுக்கீடு ரத்தானதை உறுதிசெய்ய முடியவில்லை. மீண்டும் முயலுங்கள்.",
        session: "ஒதுக்கீட்டை நிர்வகிக்க கணக்குப் பக்கத்தில் மீண்டும் உள்நுழையுங்கள்."
    )
}

struct StorefrontCopy {
    let area: String
    let preview: String
    let deliverTo: String
    let checkLocation: String
    let categories: String
    let catalog: String
    let search: String
    let shortSearch: String
    let clearSearch: String
    let packDetails: String
    let expiry: String
    let useBy: String
    let bestBefore: String
    let add: String
    let remove: String
    let basket: String
    let subtotal: String
    let emptyBasket: String
    let orderingPaused: String
    let close: String
    let loading: String
    let loadError: String
    let refreshError: String
    let refreshCatalog: String
    let retry: String
    let unavailable: String
    let emptyCatalog: String
    let emptySearch: String

    static let english = Self(
        area: "Ramanathapuram city center",
        preview: "Sample catalog",
        deliverTo: "Deliver to",
        checkLocation: "Check my location",
        categories: "Shop by category",
        catalog: "Shop essentials",
        search: "Search groceries",
        shortSearch: "Search",
        clearSearch: "Clear search",
        packDetails: "Pack details",
        expiry: "Expiry",
        useBy: "Use by",
        bestBefore: "Best before",
        add: "Add",
        remove: "Remove",
        basket: "Basket",
        subtotal: "Item subtotal",
        emptyBasket: "Your basket is empty.",
        orderingPaused: "Ordering is currently closed.",
        close: "Done",
        loading: "Loading the catalog…",
        loadError: "The catalog could not be loaded.",
        refreshError: "The catalog could not be refreshed.",
        refreshCatalog: "Refresh catalog",
        retry: "Try again",
        unavailable: "The storefront connection is unavailable.",
        emptyCatalog: "Products aren’t available yet.",
        emptySearch: "No items match your search."
    )

    static let tamil = Self(
        area: "இராமநாதபுரம் நகர மையம்",
        preview: "மாதிரி பட்டியல்",
        deliverTo: "விநியோக இடம்",
        checkLocation: "என் இருப்பிடத்தைச் சரிபார்",
        categories: "வகை வாரியாக வாங்குங்கள்",
        catalog: "அத்தியாவசியப் பொருட்கள்",
        search: "மளிகைப் பொருட்களைத் தேடுங்கள்",
        shortSearch: "தேடுங்கள்",
        clearSearch: "தேடலை அழி",
        packDetails: "பொதி விவரங்கள்",
        expiry: "காலாவதி",
        useBy: "இதற்குள் பயன்படுத்தவும்",
        bestBefore: "சிறந்த பயன்பாட்டு நாள்",
        add: "சேர்",
        remove: "நீக்கு",
        basket: "கூடை",
        subtotal: "பொருட்களின் மொத்தம்",
        emptyBasket: "உங்கள் கூடை காலியாக உள்ளது.",
        orderingPaused: "தற்போது ஆர்டர்கள் ஏற்கப்படவில்லை.",
        close: "மூடு",
        loading: "பொருட்கள் ஏற்றப்படுகின்றன…",
        loadError: "பொருட்களை ஏற்ற முடியவில்லை.",
        refreshError: "பொருள் பட்டியலைப் புதுப்பிக்க முடியவில்லை.",
        refreshCatalog: "பட்டியலைப் புதுப்பி",
        retry: "மீண்டும் முயலுங்கள்",
        unavailable: "கடையுடன் இணைக்க முடியவில்லை.",
        emptyCatalog: "பொருட்கள் இன்னும் கிடைக்கவில்லை.",
        emptySearch: "உங்கள் தேடலுக்குப் பொருட்கள் கிடைக்கவில்லை."
    )
}
