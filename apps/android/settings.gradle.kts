pluginManagement {
    repositories {
        google()
        mavenCentral {
            if (System.getenv("ZOOGET_ANDROID_USE_CENTRAL_MIRROR") == "1") {
                setUrl("https://maven-central.storage-download.googleapis.com/maven2/")
            }
        }
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral {
            if (System.getenv("ZOOGET_ANDROID_USE_CENTRAL_MIRROR") == "1") {
                setUrl("https://maven-central.storage-download.googleapis.com/maven2/")
            }
        }
    }
}

rootProject.name = "ZooGet"
include(":app")
