#include <GL/glut.h>
#include <cmath>

float angle = 0.0f;

// Helper to draw a scaled sphere at a specific position
void drawPart(float x, float y, float z, float sx, float sy, float sz, float r, float g, float b) {
    glPushMatrix();
    glTranslatef(x, y, z);
    glScalef(sx, sy, sz);
    glColor3f(r, g, b);
    glutSolidSphere(1.0, 24, 24);
    glPopMatrix();
}

// Helper to draw a flat cylinder (lily pad / water)
void drawDisk(float y, float radius, float height, float r, float g, float b) {
    glPushMatrix();
    glTranslatef(0.0f, y, 0.0f);
    glRotatef(-90.0f, 1.0f, 0.0f, 0.0f);
    glColor3f(r, g, b);
    GLUquadric* quad = gluNewQuadric();
    gluCylinder(quad, radius, radius, height, 36, 1);
    glTranslatef(0.0f, 0.0f, height);
    gluDisk(quad, 0.0, radius, 36, 1);
    gluDeleteQuadric(quad);
    glPopMatrix();
}

void init() {
    glClearColor(0.55f, 0.80f, 0.95f, 1.0f); // Sky blue
    glEnable(GL_DEPTH_TEST);
    glEnable(GL_LIGHTING);
    glEnable(GL_LIGHT0);
    glEnable(GL_COLOR_MATERIAL);
    glColorMaterial(GL_FRONT, GL_AMBIENT_AND_DIFFUSE);

    GLfloat lightPos[] = { 3.0f, 6.0f, 4.0f, 1.0f };
    GLfloat ambient[]  = { 0.35f, 0.35f, 0.35f, 1.0f };
    GLfloat diffuse[]  = { 0.85f, 0.85f, 0.85f, 1.0f };
    glLightfv(GL_LIGHT0, GL_POSITION, lightPos);
    glLightfv(GL_LIGHT0, GL_AMBIENT, ambient);
    glLightfv(GL_LIGHT0, GL_DIFFUSE, diffuse);
}

void display() {
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    glLoadIdentity();

    // Camera position
    gluLookAt(0.0, 2.2, 4.8,   // Eye
              0.0, 0.5, 0.0,   // Center
              0.0, 1.0, 0.0);  // Up

    // Slowly rotate the whole scene
    glRotatef(angle, 0.0f, 1.0f, 0.0f);

    // Water & Lily Pad
    drawDisk(-0.35f, 3.5f, 0.15f, 0.12f, 0.45f, 0.75f); // Pond water
    drawDisk(-0.20f, 1.8f, 0.08f, 0.15f, 0.55f, 0.20f); // Lily pad

    // Main Body & Belly
    drawPart(0.0f, 0.45f, 0.0f, 0.95f, 0.65f, 1.05f, 0.22f, 0.72f, 0.22f); // Green body
    drawPart(0.0f, 0.32f, 0.28f, 0.72f, 0.48f, 0.78f, 0.68f, 0.92f, 0.45f); // Light belly

    // Head & Snout
    drawPart(0.0f, 0.95f, 0.45f, 0.78f, 0.48f, 0.72f, 0.22f, 0.72f, 0.22f);

    // Eye Bumps (Green)
    drawPart(-0.35f, 1.35f, 0.55f, 0.24f, 0.24f, 0.24f, 0.22f, 0.72f, 0.22f);
    drawPart( 0.35f, 1.35f, 0.55f, 0.24f, 0.24f, 0.24f, 0.22f, 0.72f, 0.22f);

    // Eyeballs (White)
    drawPart(-0.35f, 1.38f, 0.68f, 0.16f, 0.16f, 0.16f, 1.0f, 1.0f, 1.0f);
    drawPart( 0.35f, 1.38f, 0.68f, 0.16f, 0.16f, 0.16f, 1.0f, 1.0f, 1.0f);

    // Pupils (Black)
    drawPart(-0.35f, 1.39f, 0.80f, 0.08f, 0.08f, 0.08f, 0.05f, 0.05f, 0.05f);
    drawPart( 0.35f, 1.39f, 0.80f, 0.08f, 0.08f, 0.08f, 0.05f, 0.05f, 0.05f);

    // Cheeks (Pink)
    drawPart(-0.55f, 0.90f, 0.82f, 0.12f, 0.08f, 0.08f, 0.95f, 0.55f, 0.65f);
    drawPart( 0.55f, 0.90f, 0.82f, 0.12f, 0.08f, 0.08f, 0.95f, 0.55f, 0.65f);

    // Back Legs (Folded thighs + feet)
    drawPart(-0.85f, 0.25f, -0.35f, 0.32f, 0.38f, 0.52f, 0.16f, 0.55f, 0.16f);
    drawPart( 0.85f, 0.25f, -0.35f, 0.32f, 0.38f, 0.52f, 0.16f, 0.55f, 0.16f);
    drawPart(-0.95f, -0.05f, -0.05f, 0.24f, 0.10f, 0.42f, 0.16f, 0.55f, 0.16f);
    drawPart( 0.95f, -0.05f, -0.05f, 0.24f, 0.10f, 0.42f, 0.16f, 0.55f, 0.16f);

    // Front Arms
    drawPart(-0.62f, 0.22f, 0.65f, 0.14f, 0.35f, 0.14f, 0.20f, 0.65f, 0.20f);
    drawPart( 0.62f, 0.22f, 0.65f, 0.14f, 0.35f, 0.14f, 0.20f, 0.65f, 0.20f);

    glutSwapBuffers();
}

void reshape(int w, int h) {
    if (h == 0) h = 1;
    glViewport(0, 0, w, h);
    glMatrixMode(GL_PROJECTION);
    glLoadIdentity();
    gluPerspective(45.0, (double)w / (double)h, 0.1, 100.0);
    glMatrixMode(GL_MODELVIEW);
}

void timer(int value) {
    angle += 0.6f;
    if (angle >= 360.0f) angle -= 360.0f;
    glutPostRedisplay();
    glutTimerFunc(16, timer, 0); // ~60 FPS
}

int main(int argc, char** argv) {
    glutInit(&argc, argv);
    glutInitDisplayMode(GLUT_DOUBLE | GLUT_RGB | GLUT_DEPTH);
    glutInitWindowSize(800, 600);
    glutCreateWindow("3D OpenGL Frog Scene");
    init();
    glutDisplayFunc(display);
    glutReshapeFunc(reshape);
    glutTimerFunc(0, timer, 0);
    glutMainLoop();
    return 0;
}
