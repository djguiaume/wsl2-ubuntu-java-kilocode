package example.modern;

import java.util.List;

/** Java 21 sample: records, sealed interfaces and pattern matching for switch. */
public final class App {
    sealed interface Shape permits Square, Circle {}

    record Square(double side) implements Shape {}

    record Circle(double radius) implements Shape {}

    static double area(Shape s) {
        return switch (s) {
            case Square q -> q.side() * q.side();
            case Circle c -> Math.PI * c.radius() * c.radius();
        };
    }

    public static void main(String[] args) {
        var shapes = List.of(new Square(2), new Circle(1));
        double total = shapes.stream().mapToDouble(App::area).sum();
        System.out.printf("java21-app OK java.version=%s area=%.2f%n", System.getProperty("java.version"), total);
    }
}
