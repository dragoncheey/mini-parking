import SwiftUI

@main
struct ShengXinParkingApp: App {
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .tint(Theme.brand)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        NavigationStack(path: $app.path) {
            HomeView(app: app)
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .detail(let lotId):
                        LotDetailView(lotId: lotId, app: app)
                    case .share(let editLotId):
                        ShareLotView(editLotId: editLotId, app: app)
                    case .vehicles:
                        VehiclesView()
                    case .profile:
                        ProfileView()
                    }
                }
        }
        .toast($app.toast)
    }
}
